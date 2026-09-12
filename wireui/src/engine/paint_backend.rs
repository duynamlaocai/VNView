// Paint-backend seam. The engine paints through PaintScene, which is either a
// real vello::Scene (GPU, the default -- every argument forwards verbatim so
// GPU output is byte-identical to painting vello directly) or a recorded
// display list rasterized by cpu_raster (tiny-skia) on machines without a
// usable GPU adapter (Windows 7/8, GPU-less VMs, containers).
//
// The backend is decided once per process, BEFORE the first PaintScene is
// built: the window loop's Gpu::new decides from the real surface init
// (set_backend_cpu), and headless paths (tests, wireui-render) decide lazily
// via an adapter probe or WIREUI_FORCE_CPU=1.

use std::sync::atomic::{AtomicU8, Ordering};
use vello::kurbo::{self, Affine, PathEl, Rect, Shape};
use vello::peniko::{self, BlendMode, BrushRef, Color, Fill, Font};

const MODE_UNSET: u8 = 0;
const MODE_GPU: u8 = 1;
const MODE_CPU: u8 = 2;
static CPU_MODE: AtomicU8 = AtomicU8::new(MODE_UNSET);

thread_local! {
    static CPU_SCENE_OVERRIDE: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

pub fn with_cpu_scene<R>(f: impl FnOnce() -> R) -> R {
    let previous = CPU_SCENE_OVERRIDE.with(|c| c.replace(true));
    let out = f();
    CPU_SCENE_OVERRIDE.with(|c| c.set(previous));
    out
}

fn cpu_scene_forced() -> bool {
    CPU_SCENE_OVERRIDE.with(|c| c.get())
}

pub fn rgba_is_flat(rgba: &[u8], width: u32, height: u32) -> bool {
    let total = (width as usize) * (height as usize);
    if total == 0 || rgba.len() < total * 4 {
        return true;
    }
    let tolerated = total / 1000;
    let first = &rgba[..3];
    let mut differing = 0usize;
    for px in rgba[..total * 4].chunks_exact(4) {
        if &px[..3] != first {
            differing += 1;
            if differing > tolerated {
                return false;
            }
        }
    }
    true
}

// Authoritative: the window loop calls this from Gpu init before any painting.
pub fn set_backend_cpu(cpu: bool) {
    let mode = if cpu { MODE_CPU } else { MODE_GPU };
    CPU_MODE.store(mode, Ordering::Relaxed);
}

pub fn backend_is_cpu() -> bool {
    match CPU_MODE.load(Ordering::Relaxed) {
        MODE_GPU => false,
        MODE_CPU => true,
        _ => {
            let cpu = decide_backend_headless();
            let mode = if cpu { MODE_CPU } else { MODE_GPU };
            let _ = CPU_MODE.compare_exchange(
                MODE_UNSET,
                mode,
                Ordering::Relaxed,
                Ordering::Relaxed,
            );
            CPU_MODE.load(Ordering::Relaxed) == MODE_CPU
        }
    }
}

fn decide_backend_headless() -> bool {
    if std::env::var("WIREUI_FORCE_CPU").map_or(false, |v| v == "1") {
        return true;
    }
    pollster::block_on(async {
        let instance = wgpu::Instance::default();
        let hp = instance
            .request_adapter(&wgpu::RequestAdapterOptions {
                power_preference: wgpu::PowerPreference::HighPerformance,
                compatible_surface: None,
                force_fallback_adapter: false,
            })
            .await;
        if hp.is_some() {
            return false;
        }
        instance
            .request_adapter(&wgpu::RequestAdapterOptions {
                power_preference: wgpu::PowerPreference::LowPower,
                compatible_surface: None,
                force_fallback_adapter: true,
            })
            .await
            .is_none()
    })
}

pub struct PaintScene {
    pub(crate) inner: Inner,
}

pub(crate) enum Inner {
    Vello(vello::Scene),
    Cpu(DisplayList),
}

#[derive(Clone, Default)]
pub struct DisplayList {
    pub(crate) cmds: Vec<Cmd>,
}

#[derive(Clone)]
pub(crate) enum Cmd {
    Fill {
        rule: Fill,
        transform: Affine,
        brush: CpuBrush,
        path: tiny_skia::Path,
    },
    Stroke {
        stroke: kurbo::Stroke,
        transform: Affine,
        brush: CpuBrush,
        path: tiny_skia::Path,
    },
    // alpha 1.0 = pure clip; < 1.0 = an opacity group. clip None = degenerate
    // clip shape (everything inside is clipped out).
    PushLayer {
        alpha: f32,
        transform: Affine,
        clip: Option<tiny_skia::Path>,
    },
    PopLayer,
    Image {
        data: peniko::Blob<u8>,
        width: u32,
        height: u32,
        transform: Affine,
    },
    GlyphRun {
        font: Font,
        font_size: f32,
        transform: Affine,
        color: Color,
        glyphs: Vec<vello::Glyph>,
    },
    BlurredRect {
        transform: Affine,
        rect: Rect,
        color: Color,
        radius: f64,
        std_dev: f64,
    },
    Append {
        list: DisplayList,
        transform: Affine,
    },
}

#[derive(Clone)]
pub(crate) enum CpuBrush {
    Solid(Color),
    LinearGradient {
        start: kurbo::Point,
        end: kurbo::Point,
        stops: Vec<(f32, Color)>,
    },
}

fn to_cpu_brush(b: BrushRef) -> CpuBrush {
    match b {
        BrushRef::Solid(c) => CpuBrush::Solid(c),
        BrushRef::Gradient(g) => match g.kind {
            peniko::GradientKind::Linear { start, end } => CpuBrush::LinearGradient {
                start,
                end,
                stops: g.stops.iter().map(|s| (s.offset, s.color)).collect(),
            },
            // Radial/sweep are unused by the engine; first stop keeps it visible.
            _ => CpuBrush::Solid(
                g.stops.first().map(|s| s.color).unwrap_or(Color::BLACK),
            ),
        },
        BrushRef::Image(_) => CpuBrush::Solid(Color::TRANSPARENT),
    }
}

// kurbo shape -> tiny-skia path, converted once at record time. 0.1 tolerance
// matches the .to_path(0.1) calls the vello path uses for the same shapes.
pub(crate) fn shape_to_path(shape: &impl Shape) -> Option<tiny_skia::Path> {
    let mut pb = tiny_skia::PathBuilder::new();
    for el in shape.path_elements(0.1) {
        match el {
            PathEl::MoveTo(p) => pb.move_to(p.x as f32, p.y as f32),
            PathEl::LineTo(p) => pb.line_to(p.x as f32, p.y as f32),
            PathEl::QuadTo(p1, p2) => {
                pb.quad_to(p1.x as f32, p1.y as f32, p2.x as f32, p2.y as f32)
            }
            PathEl::CurveTo(p1, p2, p3) => pb.cubic_to(
                p1.x as f32,
                p1.y as f32,
                p2.x as f32,
                p2.y as f32,
                p3.x as f32,
                p3.y as f32,
            ),
            PathEl::ClosePath => pb.close(),
        }
    }
    pb.finish()
}

impl Default for PaintScene {
    fn default() -> Self {
        Self::new()
    }
}

impl PaintScene {
    pub fn new() -> Self {
        let inner = if cpu_scene_forced() || backend_is_cpu() {
            Inner::Cpu(DisplayList::default())
        } else {
            Inner::Vello(vello::Scene::new())
        };
        PaintScene { inner }
    }

    pub fn as_vello(&self) -> Option<&vello::Scene> {
        match &self.inner {
            Inner::Vello(s) => Some(s),
            Inner::Cpu(_) => None,
        }
    }

    pub fn as_cpu(&self) -> Option<&DisplayList> {
        match &self.inner {
            Inner::Cpu(l) => Some(l),
            Inner::Vello(_) => None,
        }
    }

    pub fn fill<'b>(
        &mut self,
        style: Fill,
        transform: Affine,
        brush: impl Into<BrushRef<'b>>,
        brush_transform: Option<Affine>,
        shape: &impl Shape,
    ) {
        let brush = brush.into();
        match &mut self.inner {
            Inner::Vello(s) => s.fill(style, transform, brush, brush_transform, shape),
            Inner::Cpu(l) => {
                debug_assert!(brush_transform.is_none());
                if let Some(path) = shape_to_path(shape) {
                    l.cmds.push(Cmd::Fill {
                        rule: style,
                        transform,
                        brush: to_cpu_brush(brush),
                        path,
                    });
                }
            }
        }
    }

    pub fn stroke<'b>(
        &mut self,
        stroke: &kurbo::Stroke,
        transform: Affine,
        brush: impl Into<BrushRef<'b>>,
        brush_transform: Option<Affine>,
        shape: &impl Shape,
    ) {
        let brush = brush.into();
        match &mut self.inner {
            Inner::Vello(s) => s.stroke(stroke, transform, brush, brush_transform, shape),
            Inner::Cpu(l) => {
                debug_assert!(brush_transform.is_none());
                if let Some(path) = shape_to_path(shape) {
                    l.cmds.push(Cmd::Stroke {
                        stroke: stroke.clone(),
                        transform,
                        brush: to_cpu_brush(brush),
                        path,
                    });
                }
            }
        }
    }

    pub fn push_layer(
        &mut self,
        blend: impl Into<BlendMode>,
        alpha: f32,
        transform: Affine,
        clip: &impl Shape,
    ) {
        let blend = blend.into();
        match &mut self.inner {
            Inner::Vello(s) => s.push_layer(blend, alpha, transform, clip),
            Inner::Cpu(l) => l.cmds.push(Cmd::PushLayer {
                alpha,
                transform,
                clip: shape_to_path(clip),
            }),
        }
    }

    pub fn pop_layer(&mut self) {
        match &mut self.inner {
            Inner::Vello(s) => s.pop_layer(),
            Inner::Cpu(l) => l.cmds.push(Cmd::PopLayer),
        }
    }

    pub fn draw_image(&mut self, image: &peniko::Image, transform: Affine) {
        match &mut self.inner {
            Inner::Vello(s) => s.draw_image(image, transform),
            Inner::Cpu(l) => l.cmds.push(Cmd::Image {
                data: image.data.clone(),
                width: image.width,
                height: image.height,
                transform,
            }),
        }
    }

    pub fn draw_blurred_rounded_rect(
        &mut self,
        transform: Affine,
        rect: Rect,
        color: Color,
        radius: f64,
        std_dev: f64,
    ) {
        match &mut self.inner {
            Inner::Vello(s) => s.draw_blurred_rounded_rect(transform, rect, color, radius, std_dev),
            Inner::Cpu(l) => l.cmds.push(Cmd::BlurredRect {
                transform,
                rect,
                color,
                radius,
                std_dev,
            }),
        }
    }

    pub fn append(&mut self, other: &PaintScene, transform: Option<Affine>) {
        match (&mut self.inner, &other.inner) {
            (Inner::Vello(s), Inner::Vello(o)) => s.append(o, transform),
            (Inner::Cpu(l), Inner::Cpu(o)) => l.cmds.push(Cmd::Append {
                list: o.clone(),
                transform: transform.unwrap_or(Affine::IDENTITY),
            }),
            // Impossible per-process (the backend is fixed before any scene is
            // built); losing a subtree beats corrupting the scene in release.
            _ => debug_assert!(false, "mixed paint backends in append"),
        }
    }

    pub fn draw_glyphs(&mut self, font: &Font) -> DrawGlyphsBuilder<'_> {
        DrawGlyphsBuilder {
            scene: self,
            font: font.clone(),
            font_size: 16.0,
            transform: Affine::IDENTITY,
            brush: Color::BLACK,
        }
    }
}

pub struct DrawGlyphsBuilder<'a> {
    scene: &'a mut PaintScene,
    font: Font,
    font_size: f32,
    transform: Affine,
    brush: Color,
}

impl<'a> DrawGlyphsBuilder<'a> {
    pub fn font_size(mut self, size: f32) -> Self {
        self.font_size = size;
        self
    }

    pub fn transform(mut self, transform: Affine) -> Self {
        self.transform = transform;
        self
    }

    pub fn brush<'b>(mut self, brush: impl Into<BrushRef<'b>>) -> Self {
        if let BrushRef::Solid(c) = brush.into() {
            self.brush = c;
        }
        self
    }

    pub fn draw(self, style: Fill, glyphs: impl Iterator<Item = vello::Glyph>) {
        match &mut self.scene.inner {
            Inner::Vello(s) => {
                s.draw_glyphs(&self.font)
                    .font_size(self.font_size)
                    .transform(self.transform)
                    .brush(self.brush)
                    .draw(style, glyphs);
            }
            Inner::Cpu(l) => {
                let glyphs: Vec<vello::Glyph> = glyphs.collect();
                if !glyphs.is_empty() {
                    l.cmds.push(Cmd::GlyphRun {
                        font: self.font,
                        font_size: self.font_size,
                        transform: self.transform,
                        color: self.brush,
                        glyphs,
                    });
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::rgba_is_flat;

    fn solid(w: u32, h: u32, rgb: [u8; 3]) -> Vec<u8> {
        let mut v = Vec::with_capacity((w * h * 4) as usize);
        for _ in 0..w * h {
            v.extend_from_slice(&[rgb[0], rgb[1], rgb[2], 255]);
        }
        v
    }

    #[test]
    fn solid_frame_is_flat() {
        assert!(rgba_is_flat(&solid(64, 64, [0, 0, 0]), 64, 64));
        assert!(rgba_is_flat(&solid(64, 64, [255, 255, 255]), 64, 64));
    }

    #[test]
    fn a_few_stray_pixels_still_count_as_flat() {
        let mut px = solid(100, 100, [0, 0, 0]);
        for i in 1..=10 {
            px[i * 4] = 255;
        }
        assert!(rgba_is_flat(&px, 100, 100));
    }

    #[test]
    fn a_line_of_content_is_not_flat() {
        let mut px = solid(100, 100, [255, 255, 255]);
        for x in 0..100 {
            let i = (50 * 100 + x) * 4;
            px[i] = 0;
            px[i + 1] = 0;
            px[i + 2] = 0;
        }
        assert!(!rgba_is_flat(&px, 100, 100));
    }

    #[test]
    fn short_buffer_is_treated_as_flat() {
        assert!(rgba_is_flat(&[0u8; 8], 4, 4));
    }
}
