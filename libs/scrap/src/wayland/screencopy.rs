use super::capturable::{Capturable, PixelProvider, Recorder};
use hbb_common::{
    config::Config,
    libc, log,
    platform::linux::{get_wayland_displays, WaylandDisplayInfo},
};
use sctk::{
    reexports::{
        client::{
            backend::WaylandError,
            globals::{registry_queue_init, GlobalList, GlobalListContents},
            protocol::{
                wl_buffer::{self, WlBuffer},
                wl_output::{self, WlOutput},
                wl_registry::{self, WlRegistry},
                wl_shm::{self, WlShm},
            },
            Connection, Dispatch, EventQueue, Proxy, QueueHandle, WEnum,
        },
        protocols_wlr::{
            output_power_management::v1::client::{
                zwlr_output_power_manager_v1::{self, ZwlrOutputPowerManagerV1},
                zwlr_output_power_v1::{self, ZwlrOutputPowerV1},
            },
            screencopy::v1::client::{
                zwlr_screencopy_frame_v1::{self, ZwlrScreencopyFrameV1},
                zwlr_screencopy_manager_v1::{self, ZwlrScreencopyManagerV1},
            },
        },
    },
    shm::{raw::RawPool, Shm},
};
use std::{
    error::Error,
    io,
    os::fd::AsRawFd,
    time::{Duration, Instant},
};

const UNATTENDED_OPTION: &str = "enable-drm-capture";
const DISPLAY_WAKE_OPTION: &str = "enable-drm-display-wake";
const WAKE_CHECK_GAP: Duration = Duration::from_secs(5);
const WAKE_CHECK_TIMEOUT: Duration = Duration::from_millis(300);

pub fn compositor_offers_screencopy() -> bool {
    match probe() {
        Ok(offered) => offered,
        Err(err) => {
            log::debug!("wayland screencopy probe failed: {}", err);
            false
        }
    }
}

pub fn unattended_switch_on() -> bool {
    Config::get_bool_option(UNATTENDED_OPTION)
}

pub fn usable() -> bool {
    super::pipewire::is_server_running() && unattended_switch_on() && compositor_offers_screencopy()
}

struct Probe;

impl Dispatch<WlRegistry, GlobalListContents> for Probe {
    fn event(
        _: &mut Self,
        _: &WlRegistry,
        _: wl_registry::Event,
        _: &GlobalListContents,
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

fn probe() -> Result<bool, Box<dyn Error>> {
    let conn = Connection::connect_to_env()?;
    let (globals, _queue) = registry_queue_init::<Probe>(&conn)?;
    Ok(offers_screencopy(&globals))
}

fn offers_screencopy(globals: &GlobalList) -> bool {
    let wanted = ZwlrScreencopyManagerV1::interface().name;
    globals
        .contents()
        .with_list(|list| list.iter().any(|g| g.interface == wanted))
}

#[derive(Debug, Clone)]
pub struct ScreencopyCapturable {
    output_name: String,
    output_index: usize,
    transform: i32,
    pub primary: bool,
    pub position: (i32, i32),
    pub logical_size: (usize, usize),
    pub physical_size: (usize, usize),
}

fn turned(transform: i32) -> bool {
    transform == 90 || transform == 270
}

impl ScreencopyCapturable {
    fn from_info(index: usize, info: &WaylandDisplayInfo, primary: bool) -> Self {
        let mode = (info.width.max(0) as usize, info.height.max(0) as usize);
        let physical_size = if turned(info.transform) {
            (mode.1, mode.0)
        } else {
            mode
        };
        let logical_size = info
            .logical_size
            .map(|(w, h)| (w.max(0) as usize, h.max(0) as usize))
            .unwrap_or(physical_size);
        Self {
            output_name: info.name.clone(),
            output_index: index,
            transform: info.transform,
            primary,
            position: (info.x, info.y),
            logical_size,
            physical_size,
        }
    }
}

pub fn get_capturables() -> Result<Vec<ScreencopyCapturable>, Box<dyn Error>> {
    let infos = get_wayland_displays()?;
    if infos.is_empty() {
        return Err("the compositor reported no outputs".into());
    }
    let primary = infos
        .iter()
        .position(|d| d.x == 0 && d.y == 0)
        .unwrap_or(0);
    Ok(infos
        .iter()
        .enumerate()
        .map(|(i, info)| ScreencopyCapturable::from_info(i, info, i == primary))
        .collect())
}

impl Capturable for ScreencopyCapturable {
    fn name(&self) -> String {
        format!("Screencopy output {}", self.output_name)
    }

    fn geometry_relative(&self) -> Result<(f64, f64, f64, f64), Box<dyn Error>> {
        Ok((0.0, 0.0, 1.0, 1.0))
    }

    fn before_input(&mut self) -> Result<(), Box<dyn Error>> {
        Ok(())
    }

    fn recorder(&self, capture_cursor: bool) -> Result<Box<dyn Recorder>, Box<dyn Error>> {
        Ok(Box::new(ScreencopyRecorder::new(self, capture_cursor)?))
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
struct BufferSpec {
    format: wl_shm::Format,
    width: u32,
    height: u32,
    stride: u32,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum OutputPower {
    On,
    Off,
    Unknown,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum FrameState {
    Waiting,
    Ready,
    Failed,
}

struct State {
    outputs: Vec<(WlOutput, String)>,
    spec: Option<BufferSpec>,
    buffer_done: bool,
    y_invert: bool,
    frame: FrameState,
    output_power: Option<OutputPower>,
}

impl State {
    fn reset_frame(&mut self) {
        self.spec = None;
        self.buffer_done = false;
        self.y_invert = false;
        self.frame = FrameState::Waiting;
    }
}

pub struct ScreencopyRecorder {
    _conn: Connection,
    queue: EventQueue<State>,
    state: State,
    manager: ZwlrScreencopyManagerV1,
    output: WlOutput,
    power_manager: Option<ZwlrOutputPowerManagerV1>,
    last_wake_check: Option<Instant>,
    shm: Shm,
    pool: Option<RawPool>,
    buffer: Option<(WlBuffer, BufferSpec)>,
    pending: Option<ZwlrScreencopyFrameV1>,
    overlay_cursor: bool,
    copied_once: bool,
    transform: i32,
    pixels: Vec<u8>,
    turned_pixels: Vec<u8>,
}

impl ScreencopyRecorder {
    fn new(target: &ScreencopyCapturable, overlay_cursor: bool) -> Result<Self, Box<dyn Error>> {
        let conn = Connection::connect_to_env()?;
        let (globals, mut queue) = registry_queue_init::<State>(&conn)?;
        let qh = queue.handle();
        let manager: ZwlrScreencopyManagerV1 = globals.bind(&qh, 1..=3, ())?;
        let wl_shm: WlShm = globals.bind(&qh, 1..=1, ())?;
        let advertised: Vec<(u32, u32)> = globals.contents().with_list(|list| {
            list.iter()
                .filter(|g| g.interface == WlOutput::interface().name)
                .map(|g| (g.name, g.version))
                .collect()
        });
        let outputs = advertised
            .into_iter()
            .map(|(name, version)| {
                let output: WlOutput = globals.registry().bind(name, version.min(4), &qh, ());
                (output, String::new())
            })
            .collect();
        let mut state = State {
            outputs,
            spec: None,
            buffer_done: false,
            y_invert: false,
            frame: FrameState::Waiting,
            output_power: None,
        };
        queue.roundtrip(&mut state)?;
        let output = pick_output(&state.outputs, &target.output_name, target.output_index)
            .ok_or_else(|| format!("output {} is gone", target.output_name))?;
        let power_manager = if Config::get_option(DISPLAY_WAKE_OPTION) == "N" {
            None
        } else {
            globals.bind::<ZwlrOutputPowerManagerV1, _, _>(&qh, 1..=1, ()).ok()
        };
        Ok(Self {
            _conn: conn,
            queue,
            state,
            manager,
            output,
            power_manager,
            last_wake_check: None,
            shm: Shm::from(wl_shm),
            pool: None,
            buffer: None,
            pending: None,
            overlay_cursor,
            copied_once: false,
            transform: target.transform,
            pixels: Vec::new(),
            turned_pixels: Vec::new(),
        })
    }

    fn dispatch_until(
        &mut self,
        deadline: Instant,
        done: impl Fn(&State) -> bool,
    ) -> Result<bool, Box<dyn Error>> {
        loop {
            self.queue.dispatch_pending(&mut self.state)?;
            if done(&self.state) {
                return Ok(true);
            }
            let now = Instant::now();
            if now >= deadline {
                return Ok(false);
            }
            self.queue.flush()?;
            let Some(guard) = self.queue.prepare_read() else {
                continue;
            };
            let mut pfd = libc::pollfd {
                fd: guard.connection_fd().as_raw_fd(),
                events: libc::POLLIN,
                revents: 0,
            };
            let wait_ms = (deadline - now).as_millis().clamp(1, i32::MAX as u128) as i32;
            if unsafe { libc::poll(&mut pfd, 1, wait_ms) } > 0 {
                match guard.read() {
                    Ok(_) => {}
                    Err(WaylandError::Io(err)) if err.kind() == io::ErrorKind::WouldBlock => {}
                    Err(err) => return Err(err.into()),
                }
            }
        }
    }

    fn buffer_for(&mut self, spec: BufferSpec) -> Result<WlBuffer, Box<dyn Error>> {
        if let Some((buffer, current)) = &self.buffer {
            if *current == spec {
                return Ok(buffer.clone());
            }
        }
        if let Some((old, _)) = self.buffer.take() {
            old.destroy();
        }
        let size = spec.stride as usize * spec.height as usize;
        if self.pool.is_none() {
            self.pool = Some(RawPool::new(size, &self.shm)?);
        }
        let pool = self.pool.as_mut().ok_or("no capture pool")?;
        pool.resize(size)?;
        let buffer = pool.create_buffer(
            0,
            spec.width as i32,
            spec.height as i32,
            spec.stride as i32,
            spec.format,
            (),
            &self.queue.handle(),
        );
        self.buffer = Some((buffer.clone(), spec));
        Ok(buffer)
    }

    fn wake_output_if_due(&mut self) -> Result<(), Box<dyn Error>> {
        let Some(manager) = self.power_manager.clone() else {
            return Ok(());
        };
        if matches!(self.last_wake_check, Some(at) if at.elapsed() < WAKE_CHECK_GAP) {
            return Ok(());
        }
        self.last_wake_check = Some(Instant::now());
        self.state.output_power = None;
        let power = manager.get_output_power(&self.output, &self.queue.handle(), ());
        self.dispatch_until(Instant::now() + WAKE_CHECK_TIMEOUT, |s| {
            s.output_power.is_some()
        })?;
        if self.state.output_power == Some(OutputPower::Off) {
            log::info!("turning on the captured Wayland output");
            power.set_mode(zwlr_output_power_v1::Mode::On);
        }
        power.destroy();
        self.queue.flush()?;
        Ok(())
    }

    fn start_frame(&mut self, deadline: Instant) -> Result<(), Box<dyn Error>> {
        self.state.reset_frame();
        let frame = self.manager.capture_output(
            self.overlay_cursor as i32,
            &self.output,
            &self.queue.handle(),
            (),
        );
        let lists_buffers_done = self.manager.version() >= 3;
        let described = self.dispatch_until(deadline, |s| {
            s.frame == FrameState::Failed
                || (s.spec.is_some() && (!lists_buffers_done || s.buffer_done))
        })?;
        if !described || self.state.frame == FrameState::Failed {
            frame.destroy();
            if described {
                return Err("the compositor refused to capture the output".into());
            }
            return Ok(());
        }
        let spec = self
            .state
            .spec
            .ok_or("the compositor offered no shared memory buffer")?;
        let buffer = self.buffer_for(spec)?;
        if self.copied_once && self.manager.version() >= 2 {
            frame.copy_with_damage(&buffer);
        } else {
            frame.copy(&buffer);
        }
        self.pending = Some(frame);
        Ok(())
    }

    fn take_pixels(&mut self) -> Result<PixelProvider<'_>, Box<dyn Error>> {
        let spec = self
            .buffer
            .as_ref()
            .map(|(_, spec)| *spec)
            .ok_or("no capture buffer")?;
        let blue_first = match spec.format {
            wl_shm::Format::Xrgb8888 | wl_shm::Format::Argb8888 => true,
            wl_shm::Format::Xbgr8888 | wl_shm::Format::Abgr8888 => false,
            other => return Err(format!("unsupported screencopy format {:?}", other).into()),
        };
        let (width, height, stride) = (
            spec.width as usize,
            spec.height as usize,
            spec.stride as usize,
        );
        let row = width * 4;
        if stride < row {
            return Err("screencopy stride is shorter than a row".into());
        }
        let pool = self.pool.as_mut().ok_or("no capture pool")?;
        let mapped: &[u8] = &pool.mmap()[..stride * height];
        let as_is = stride == row && !self.state.y_invert && self.transform == 0;
        if as_is {
            return Ok(provider(blue_first, width, height, mapped));
        }
        self.pixels.resize(row * height, 0);
        for y in 0..height {
            let src_y = if self.state.y_invert { height - 1 - y } else { y };
            self.pixels[y * row..(y + 1) * row]
                .copy_from_slice(&mapped[src_y * stride..src_y * stride + row]);
        }
        if self.transform == 0 {
            return Ok(provider(blue_first, width, height, &self.pixels));
        }
        let (w, h) = turn(
            &self.pixels,
            width,
            height,
            self.transform,
            &mut self.turned_pixels,
        );
        Ok(provider(blue_first, w, h, &self.turned_pixels))
    }
}

fn provider(blue_first: bool, width: usize, height: usize, data: &[u8]) -> PixelProvider<'_> {
    if blue_first {
        PixelProvider::BGR0(width, height, data)
    } else {
        PixelProvider::RGB0(width, height, data)
    }
}

fn turn(src: &[u8], width: usize, height: usize, degrees: i32, dst: &mut Vec<u8>) -> (usize, usize) {
    dst.resize(src.len(), 0);
    let (out_w, out_h) = if turned(degrees) {
        (height, width)
    } else {
        (width, height)
    };
    for y in 0..height {
        for x in 0..width {
            let (dx, dy) = match degrees {
                90 => (height - 1 - y, x),
                180 => (width - 1 - x, height - 1 - y),
                270 => (y, width - 1 - x),
                _ => (x, y),
            };
            let s = (y * width + x) * 4;
            let d = (dy * out_w + dx) * 4;
            dst[d..d + 4].copy_from_slice(&src[s..s + 4]);
        }
    }
    (out_w, out_h)
}

fn pick_output(outputs: &[(WlOutput, String)], name: &str, index: usize) -> Option<WlOutput> {
    if !name.is_empty() {
        if let Some((output, _)) = outputs.iter().find(|(_, n)| n == name) {
            return Some(output.clone());
        }
    }
    outputs.get(index).map(|(output, _)| output.clone())
}

impl Recorder for ScreencopyRecorder {
    fn capture(&mut self, timeout_ms: u64) -> Result<PixelProvider<'_>, Box<dyn Error>> {
        let deadline = Instant::now() + Duration::from_millis(timeout_ms);
        if !self.copied_once || self.pending.is_some() {
            self.wake_output_if_due()?;
        }
        if self.pending.is_none() {
            self.start_frame(deadline)?;
            if self.pending.is_none() {
                return Ok(PixelProvider::NONE);
            }
        }
        if !self.dispatch_until(deadline, |s| s.frame != FrameState::Waiting)? {
            return Ok(PixelProvider::NONE);
        }
        if let Some(frame) = self.pending.take() {
            frame.destroy();
        }
        if self.state.frame == FrameState::Failed {
            return Err("the compositor could not copy the output".into());
        }
        self.copied_once = true;
        self.take_pixels()
    }
}

impl Drop for ScreencopyRecorder {
    fn drop(&mut self) {
        if let Some(frame) = self.pending.take() {
            frame.destroy();
        }
        if let Some((buffer, _)) = self.buffer.take() {
            buffer.destroy();
        }
        if let Some(manager) = self.power_manager.take() {
            manager.destroy();
        }
        for (output, _) in self.state.outputs.drain(..) {
            if output.version() >= 3 {
                output.release();
            }
        }
        self.manager.destroy();
        let _ = self.queue.flush();
    }
}

impl Dispatch<WlRegistry, GlobalListContents> for State {
    fn event(
        _: &mut Self,
        _: &WlRegistry,
        _: wl_registry::Event,
        _: &GlobalListContents,
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

impl Dispatch<WlOutput, ()> for State {
    fn event(
        state: &mut Self,
        output: &WlOutput,
        event: wl_output::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        if let wl_output::Event::Name { name } = event {
            if let Some(entry) = state.outputs.iter_mut().find(|(o, _)| o == output) {
                entry.1 = name;
            }
        }
    }
}

impl Dispatch<WlShm, ()> for State {
    fn event(
        _: &mut Self,
        _: &WlShm,
        _: wl_shm::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

impl Dispatch<WlBuffer, ()> for State {
    fn event(
        _: &mut Self,
        _: &WlBuffer,
        _: wl_buffer::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

impl Dispatch<ZwlrScreencopyManagerV1, ()> for State {
    fn event(
        _: &mut Self,
        _: &ZwlrScreencopyManagerV1,
        _: zwlr_screencopy_manager_v1::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

impl Dispatch<ZwlrOutputPowerManagerV1, ()> for State {
    fn event(
        _: &mut Self,
        _: &ZwlrOutputPowerManagerV1,
        _: zwlr_output_power_manager_v1::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
    }
}

impl Dispatch<ZwlrOutputPowerV1, ()> for State {
    fn event(
        state: &mut Self,
        _: &ZwlrOutputPowerV1,
        event: zwlr_output_power_v1::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        state.output_power = Some(match event {
            zwlr_output_power_v1::Event::Mode {
                mode: WEnum::Value(zwlr_output_power_v1::Mode::Off),
            } => OutputPower::Off,
            zwlr_output_power_v1::Event::Mode { .. } => OutputPower::On,
            _ => OutputPower::Unknown,
        });
    }
}

impl Dispatch<ZwlrScreencopyFrameV1, ()> for State {
    fn event(
        state: &mut Self,
        _: &ZwlrScreencopyFrameV1,
        event: zwlr_screencopy_frame_v1::Event,
        _: &(),
        _: &Connection,
        _: &QueueHandle<Self>,
    ) {
        match event {
            zwlr_screencopy_frame_v1::Event::Buffer {
                format: WEnum::Value(format),
                width,
                height,
                stride,
            } => {
                if state.spec.is_none() {
                    state.spec = Some(BufferSpec {
                        format,
                        width,
                        height,
                        stride,
                    });
                }
            }
            zwlr_screencopy_frame_v1::Event::Flags {
                flags: WEnum::Value(flags),
            } => {
                state.y_invert = flags.contains(zwlr_screencopy_frame_v1::Flags::YInvert);
            }
            zwlr_screencopy_frame_v1::Event::BufferDone => state.buffer_done = true,
            zwlr_screencopy_frame_v1::Event::Ready { .. } => state.frame = FrameState::Ready,
            zwlr_screencopy_frame_v1::Event::Failed => state.frame = FrameState::Failed,
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::turn;

    fn pixels(width: usize, height: usize) -> Vec<u8> {
        (0..width * height)
            .flat_map(|i| [i as u8, 0, 0, 0])
            .collect()
    }

    fn ids(data: &[u8]) -> Vec<u8> {
        data.chunks(4).map(|p| p[0]).collect()
    }

    #[test]
    fn half_turn_reverses_the_picture() {
        let mut out = Vec::new();
        assert_eq!(turn(&pixels(3, 2), 3, 2, 180, &mut out), (3, 2));
        assert_eq!(ids(&out), vec![5, 4, 3, 2, 1, 0]);
    }

    #[test]
    fn quarter_turns_swap_the_sides() {
        let mut out = Vec::new();
        assert_eq!(turn(&pixels(3, 2), 3, 2, 90, &mut out), (2, 3));
        assert_eq!(ids(&out), vec![3, 0, 4, 1, 5, 2]);
        assert_eq!(turn(&pixels(3, 2), 3, 2, 270, &mut out), (2, 3));
        assert_eq!(ids(&out), vec![2, 5, 1, 4, 0, 3]);
    }
}
