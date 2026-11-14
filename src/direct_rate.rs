use std::{
    collections::{BTreeMap, BTreeSet, VecDeque},
    time::{Duration, Instant},
};

const HEADER: usize = 24;
const PUSH: u8 = 81;
const ACK: u8 = 82;
const SEGMENT_BYTES: usize = 1200;
const START_WINDOW: usize = 32;
const MIN_WINDOW: usize = 16;
const MIN_RATE: f64 = 32_000.0;
const STARTUP_GAIN: f64 = 2.885;
const STARTUP_WINDOW_GAIN: f64 = 2.0;
const CRUISE_GAINS: [f64; 8] = [1.25, 0.75, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0];
const CRUISE_WINDOW_GAIN: f64 = 1.5;
const BW_ROUNDS: u64 = 10;
const GROWTH: f64 = 1.25;
const FLAT_ROUNDS: u32 = 3;
const LOSS_LIMIT: f64 = 0.05;
const LOSS_MIN_SEGMENTS: u32 = 4;
const ACK_DELAY: Duration = Duration::from_millis(10);
const MIN_PHASE: Duration = Duration::from_millis(10);
const MIN_RTT_WINDOW: Duration = Duration::from_secs(10);
const PROBE_RTT_TIME: Duration = Duration::from_millis(200);
const PROBE_RTT_WINDOW_GAIN: f64 = 0.5;
const CLEAN_SAMPLE: f64 = 1.1;
const BURST: Duration = Duration::from_millis(20);
const RESEND_SLACK: Duration = Duration::from_millis(50);
const BUSY_SEGMENTS: usize = 32;

pub struct Segment {
    pub cmd: u8,
    pub sn: u32,
    pub una: u32,
    pub wnd: u16,
    pub len: usize,
    pub at: usize,
}

pub fn segments(datagram: &[u8]) -> Vec<Segment> {
    let mut found = Vec::new();
    let mut at = 0;
    while let Some(header) = datagram.get(at..at + HEADER) {
        let word = |from: usize| u32::from_le_bytes([header[from], header[from + 1], header[from + 2], header[from + 3]]);
        let len = word(20) as usize;
        let Some(end) = (at + HEADER).checked_add(len).filter(|end| *end <= datagram.len()) else {
            break;
        };
        found.push(Segment {
            cmd: header[4],
            sn: word(12),
            una: word(16),
            wnd: u16::from_le_bytes([header[6], header[7]]),
            len,
            at,
        });
        at = end;
    }
    found
}

pub fn split(datagram: &[u8]) -> (Vec<u8>, Vec<(u32, &[u8])>) {
    let mut control = Vec::new();
    let mut data = Vec::new();
    for segment in segments(datagram) {
        let bytes = &datagram[segment.at..segment.at + HEADER + segment.len];
        if segment.cmd == PUSH {
            data.push((segment.sn, bytes));
        } else {
            control.extend_from_slice(bytes);
        }
    }
    (control, data)
}

pub fn keep_data(datagram: &[u8], mut keep: impl FnMut(u32) -> bool) -> Vec<u8> {
    let mut kept = Vec::with_capacity(datagram.len());
    for segment in segments(datagram) {
        if segment.cmd != PUSH || keep(segment.sn) {
            kept.extend_from_slice(&datagram[segment.at..segment.at + HEADER + segment.len]);
        }
    }
    kept
}

pub fn data_numbers(datagram: &[u8]) -> Vec<u32> {
    segments(datagram).into_iter().filter(|segment| segment.cmd == PUSH).map(|segment| segment.sn).collect()
}

pub fn latest_state(datagram: &[u8]) -> Option<(u16, u32)> {
    segments(datagram).last().map(|segment| (segment.wnd, segment.una))
}

pub fn refresh(datagram: &mut [u8], wnd: u16, una: u32) {
    for segment in segments(datagram) {
        datagram[segment.at + 6..segment.at + 8].copy_from_slice(&wnd.to_le_bytes());
        datagram[segment.at + 16..segment.at + 20].copy_from_slice(&una.to_le_bytes());
    }
}

pub fn limit_window(datagram: &mut [u8], window: u16) {
    for segment in segments(datagram) {
        datagram[segment.at + 6..segment.at + 8].copy_from_slice(&segment.wnd.min(window).to_le_bytes());
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Fate {
    New,
    Missed,
    InFlight,
    Done,
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum Phase {
    Startup,
    Drain,
    Cruise,
    ProbeRtt,
}

struct Sent {
    bytes: usize,
    sent_at: Instant,
    last_sent_at: Instant,
    release: u64,
    delivered: u64,
    delivered_at: Instant,
    first_sent_at: Instant,
    app_limited: bool,
    resent: bool,
}

pub struct Speed {
    sent: BTreeMap<u32, Sent>,
    next_sn: Option<u32>,
    peer_una: u32,
    peer_acked: BTreeSet<u32>,
    probe_until: Option<Instant>,
    probe_min: Option<Duration>,
    probe_started: Option<Instant>,
    releases: u64,
    newest_delivered_release: u64,
    inflight: usize,
    delivered: u64,
    delivered_at: Instant,
    first_sent_at: Instant,
    min_rtt: Duration,
    min_rtt_at: Option<Instant>,
    srtt: Duration,
    samples: VecDeque<(u64, f64)>,
    btl_bw: f64,
    round: u64,
    next_round_delivered: u64,
    round_sent: u32,
    round_resent: u32,
    round_app_limited: bool,
    phase: Phase,
    full_bw: f64,
    flat_rounds: u32,
    cycle: usize,
    cycle_at: Instant,
    max_window: usize,
    window: usize,
    pacing: f64,
    tokens: f64,
    refilled: Instant,
}

impl Speed {
    pub fn new(rtt: Duration, max_window: u16, now: Instant) -> Speed {
        let rtt = rtt.max(Duration::from_millis(1));
        let max_window = (max_window as usize).max(MIN_WINDOW);
        Speed {
            sent: BTreeMap::new(),
            next_sn: None,
            peer_una: 0,
            peer_acked: BTreeSet::new(),
            probe_until: None,
            probe_min: None,
            probe_started: None,
            releases: 0,
            newest_delivered_release: 0,
            inflight: 0,
            delivered: 0,
            delivered_at: now,
            first_sent_at: now,
            min_rtt: rtt,
            min_rtt_at: None,
            srtt: rtt,
            samples: VecDeque::new(),
            btl_bw: 0.0,
            round: 0,
            next_round_delivered: 0,
            round_sent: 0,
            round_resent: 0,
            round_app_limited: false,
            phase: Phase::Startup,
            full_bw: 0.0,
            flat_rounds: 0,
            cycle: 0,
            cycle_at: now,
            max_window,
            window: START_WINDOW.min(max_window),
            pacing: STARTUP_GAIN * (START_WINDOW * SEGMENT_BYTES) as f64 / rtt.as_secs_f64(),
            tokens: (2 * SEGMENT_BYTES) as f64,
            refilled: now,
        }
    }

    pub fn pacing_rate(&self) -> f64 {
        self.pacing.max(MIN_RATE)
    }

    pub fn window(&self) -> u16 {
        self.window.min(u16::MAX as usize) as u16
    }

    pub fn may_send(&mut self, bytes: usize, now: Instant) -> bool {
        let rate = self.pacing_rate();
        let elapsed = now.saturating_duration_since(self.refilled).as_secs_f64();
        self.tokens = (self.tokens + rate * elapsed).min(rate * BURST.as_secs_f64() + (2 * SEGMENT_BYTES) as f64);
        self.refilled = now;
        if self.tokens <= 0.0 {
            return false;
        }
        self.tokens -= bytes as f64;
        true
    }

    pub fn wait_for_tokens(&self) -> Duration {
        if self.tokens > 0.0 {
            return Duration::ZERO;
        }
        Duration::from_secs_f64((1.0 - self.tokens) / self.pacing_rate()).max(Duration::from_millis(1))
    }

    pub fn fate(&self, sn: u32) -> Fate {
        if self.sent.contains_key(&sn) {
            Fate::InFlight
        } else if sn < self.peer_una || self.peer_acked.contains(&sn) {
            Fate::Done
        } else if self.next_sn.is_some_and(|next| sn < next) {
            Fate::Missed
        } else {
            Fate::New
        }
    }

    pub fn resend_too_early(&self, sn: u32, now: Instant) -> bool {
        if self.sent.len() < BUSY_SEGMENTS {
            return false;
        }
        let Some(sent) = self.sent.get(&sn) else {
            return false;
        };
        let later_arrived = self.newest_delivered_release > sent.release;
        let long_wait = self.srtt + (self.srtt / 2).max(RESEND_SLACK);
        !later_arrived && now.saturating_duration_since(sent.last_sent_at) < long_wait
    }

    pub fn on_sent(&mut self, datagram: &[u8], queued: usize, now: Instant) {
        for segment in segments(datagram) {
            if segment.cmd == PUSH {
                self.sent_segment(segment.sn, HEADER + segment.len, queued, now);
            }
        }
    }

    pub fn on_received(&mut self, datagram: &[u8], now: Instant) {
        let mut acked = 0;
        for segment in segments(datagram) {
            if segment.una > self.peer_una {
                self.peer_una = segment.una;
                self.peer_acked = self.peer_acked.split_off(&segment.una);
            }
            acked += self.delivered_below(segment.una, now);
            if segment.cmd == ACK {
                if segment.sn >= self.peer_una && self.next_sn.is_some_and(|next| segment.sn < next) {
                    self.peer_acked.insert(segment.sn);
                }
                if let Some(sent) = self.sent.remove(&segment.sn) {
                    self.deliver(sent, now);
                    acked += 1;
                }
            }
        }
        self.advance(now);
        self.steer(acked);
    }

    fn sent_segment(&mut self, sn: u32, bytes: usize, queued: usize, now: Instant) {
        self.round_sent += 1;
        self.releases += 1;
        if let Some(sent) = self.sent.get_mut(&sn) {
            self.round_resent += 1;
            sent.resent = true;
            sent.last_sent_at = now;
            sent.release = self.releases;
            return;
        }
        if self.peer_una > sn || self.peer_acked.contains(&sn) {
            return;
        }
        self.next_sn = Some(self.next_sn.map_or(sn.saturating_add(1), |next| next.max(sn.saturating_add(1))));
        if self.sent.is_empty() {
            self.first_sent_at = now;
            self.delivered_at = now;
        }
        let app_limited = 2 * (self.inflight + queued + bytes) < self.window * SEGMENT_BYTES;
        self.sent.insert(
            sn,
            Sent {
                bytes,
                sent_at: now,
                last_sent_at: now,
                release: self.releases,
                delivered: self.delivered,
                delivered_at: self.delivered_at,
                first_sent_at: self.first_sent_at,
                app_limited,
                resent: false,
            },
        );
        self.inflight += bytes;
    }

    fn delivered_below(&mut self, una: u32, now: Instant) -> usize {
        let mut acked = 0;
        while let Some(entry) = self.sent.first_entry() {
            if *entry.key() >= una {
                break;
            }
            let sent = entry.remove();
            self.deliver(sent, now);
            acked += 1;
        }
        acked
    }

    fn deliver(&mut self, sent: Sent, now: Instant) {
        self.inflight = self.inflight.saturating_sub(sent.bytes);
        self.delivered += sent.bytes as u64;
        self.delivered_at = now;
        self.newest_delivered_release = self.newest_delivered_release.max(sent.release);
        if sent.app_limited {
            self.round_app_limited = true;
        }
        if !sent.resent {
            let rtt = now.saturating_duration_since(sent.sent_at);
            if rtt > Duration::ZERO {
                if self.phase == Phase::ProbeRtt {
                    self.probe_min = Some(self.probe_min.map_or(rtt, |lowest| lowest.min(rtt)));
                }
                if self.min_rtt_at.is_none() || rtt <= self.min_rtt {
                    self.min_rtt = rtt;
                    self.min_rtt_at = Some(now);
                } else if sent.app_limited && rtt.as_secs_f64() <= self.min_rtt.as_secs_f64() * CLEAN_SAMPLE {
                    self.min_rtt_at = Some(now);
                }
                self.srtt = (self.srtt * 7 + rtt) / 8;
            }
        }
        self.first_sent_at = sent.sent_at;
        let interval = sent
            .sent_at
            .saturating_duration_since(sent.first_sent_at)
            .max(now.saturating_duration_since(sent.delivered_at));
        if interval >= self.min_rtt && interval > Duration::ZERO {
            let rate = (self.delivered - sent.delivered) as f64 / interval.as_secs_f64();
            if !sent.app_limited || rate > self.btl_bw {
                self.record(rate);
            }
        }
        if sent.delivered >= self.next_round_delivered {
            self.next_round_delivered = self.delivered;
            self.end_round(now);
        }
    }

    fn record(&mut self, rate: f64) {
        match self.samples.back_mut() {
            Some((round, best)) if *round == self.round => {
                if rate > *best {
                    *best = rate;
                }
            }
            _ => {
                self.samples.push_back((self.round, rate));
                while self.samples.front().is_some_and(|(round, _)| round + BW_ROUNDS <= self.round) {
                    self.samples.pop_front();
                }
            }
        }
        self.btl_bw = self.samples.iter().map(|(_, rate)| *rate).fold(0.0, f64::max);
    }

    fn end_round(&mut self, now: Instant) {
        self.round += 1;
        let heavy_loss = self.round_resent >= LOSS_MIN_SEGMENTS
            && self.round_resent as f64 > LOSS_LIMIT * self.round_sent.max(1) as f64;
        match self.phase {
            Phase::Startup => {
                if self.btl_bw >= self.full_bw * GROWTH {
                    self.full_bw = self.btl_bw;
                    self.flat_rounds = 0;
                } else if !self.round_app_limited {
                    self.flat_rounds += 1;
                }
                if self.flat_rounds >= FLAT_ROUNDS || heavy_loss {
                    self.phase = Phase::Drain;
                }
            }
            Phase::Cruise => {
                if heavy_loss && CRUISE_GAINS[self.cycle] > 1.0 {
                    self.next_cycle(now);
                }
            }
            Phase::Drain | Phase::ProbeRtt => {}
        }
        self.round_sent = 0;
        self.round_resent = 0;
        self.round_app_limited = false;
    }

    fn advance(&mut self, now: Instant) {
        if self.phase == Phase::Drain && (self.inflight as f64) <= self.bdp() {
            self.cruise(now);
        }
        if self.phase == Phase::Cruise
            && self.min_rtt_at.is_some_and(|at| now.saturating_duration_since(at) > MIN_RTT_WINDOW)
        {
            self.phase = Phase::ProbeRtt;
            self.probe_until = None;
            self.probe_min = None;
            self.probe_started = Some(now);
        }
        if self.phase == Phase::ProbeRtt {
            let hold = PROBE_RTT_TIME.max(self.min_rtt);
            if self.probe_until.is_none() && self.inflight <= self.target_window() * SEGMENT_BYTES {
                self.probe_until = Some(now + hold);
            }
            let overdue = self
                .probe_started
                .is_some_and(|started| now.saturating_duration_since(started) > 4 * hold + MIN_RTT_WINDOW / 10);
            if self.probe_until.is_some_and(|until| now >= until) || overdue {
                if let Some(lowest) = self.probe_min.take() {
                    self.min_rtt = lowest;
                }
                self.min_rtt_at = Some(now);
                self.cruise(now);
            }
        }
        if self.phase == Phase::Cruise && now.saturating_duration_since(self.cycle_at) >= self.min_rtt.max(MIN_PHASE) {
            self.next_cycle(now);
        }
    }

    fn cruise(&mut self, now: Instant) {
        self.phase = Phase::Cruise;
        self.cycle = 2;
        self.cycle_at = now;
        self.probe_until = None;
        self.probe_started = None;
    }

    fn steer(&mut self, acked: usize) {
        let filled = self.phase != Phase::Startup;
        if self.btl_bw > 0.0 {
            let rate = self.btl_bw * self.pacing_gain();
            if filled || rate > self.pacing {
                self.pacing = rate;
            }
        }
        let target = self.target_window();
        if filled {
            self.window = (self.window + acked).min(target);
        } else if self.window < target || self.delivered < (START_WINDOW * SEGMENT_BYTES) as u64 {
            self.window += acked;
        }
        self.window = self.window.clamp(MIN_WINDOW, self.max_window);
    }

    fn next_cycle(&mut self, now: Instant) {
        self.cycle = (self.cycle + 1) % CRUISE_GAINS.len();
        self.cycle_at = now;
    }

    fn pacing_gain(&self) -> f64 {
        match self.phase {
            Phase::Startup => STARTUP_GAIN,
            Phase::Drain => 1.0 / STARTUP_GAIN,
            Phase::Cruise => CRUISE_GAINS[self.cycle],
            Phase::ProbeRtt => 1.0,
        }
    }

    fn bdp(&self) -> f64 {
        self.btl_bw * (self.min_rtt + ACK_DELAY).as_secs_f64()
    }

    fn target_window(&self) -> usize {
        if self.btl_bw <= 0.0 {
            return START_WINDOW;
        }
        let gain = match self.phase {
            Phase::Startup | Phase::Drain => STARTUP_WINDOW_GAIN,
            Phase::Cruise => CRUISE_WINDOW_GAIN,
            Phase::ProbeRtt => PROBE_RTT_WINDOW_GAIN,
        };
        ((gain * self.bdp() / SEGMENT_BYTES as f64).ceil() as usize).clamp(MIN_WINDOW, self.max_window)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn segment(cmd: u8, wnd: u16, sn: u32, una: u32, payload: usize) -> Vec<u8> {
        let mut out = Vec::new();
        out.extend_from_slice(&7u32.to_le_bytes());
        out.push(cmd);
        out.push(0);
        out.extend_from_slice(&wnd.to_le_bytes());
        out.extend_from_slice(&0u32.to_le_bytes());
        out.extend_from_slice(&sn.to_le_bytes());
        out.extend_from_slice(&una.to_le_bytes());
        out.extend_from_slice(&(payload as u32).to_le_bytes());
        out.extend(std::iter::repeat(1u8).take(payload));
        out
    }

    fn data(sn: u32) -> Vec<u8> {
        segment(PUSH, 1024, sn, 0, 100)
    }

    #[test]
    fn segments_are_read_one_after_another_and_a_cut_one_is_left_out() {
        let mut datagram = segment(ACK, 900, 4, 3, 0);
        datagram.extend(segment(PUSH, 900, 9, 3, 100));
        datagram.extend(&segment(PUSH, 900, 10, 3, 100)[..60]);
        let found = segments(&datagram);
        assert_eq!(found.len(), 2);
        assert_eq!((found[0].cmd, found[0].sn, found[0].una, found[0].wnd), (ACK, 4, 3, 900));
        assert_eq!((found[1].cmd, found[1].sn, found[1].len), (PUSH, 9, 100));
        assert!(segments(&[0u8; 10]).is_empty());
        let mut huge = segment(PUSH, 900, 1, 0, 0);
        huge[20..24].copy_from_slice(&u32::MAX.to_le_bytes());
        assert!(segments(&huge).is_empty());
    }

    #[test]
    fn control_goes_apart_from_data_and_data_can_be_thinned() {
        let mut datagram = segment(ACK, 900, 4, 3, 0);
        datagram.extend(segment(PUSH, 900, 9, 3, 10));
        datagram.extend(segment(84, 900, 0, 3, 0));
        datagram.extend(segment(PUSH, 900, 10, 3, 10));
        let (control, pushed) = split(&datagram);
        assert_eq!(segments(&control).iter().map(|segment| segment.cmd).collect::<Vec<_>>(), vec![ACK, 84]);
        assert_eq!(pushed.iter().map(|(sn, bytes)| (*sn, bytes.len())).collect::<Vec<_>>(), vec![(9, 34), (10, 34)]);
        let kept = keep_data(&datagram, |sn| sn != 9);
        assert_eq!(data_numbers(&kept), vec![10]);
        assert_eq!(segments(&kept).len(), 3);
    }

    #[test]
    fn queued_data_leaves_with_the_newest_window_and_acknowledgement() {
        let mut datagram = segment(PUSH, 0, 9, 3, 10);
        datagram.extend(segment(PUSH, 0, 10, 3, 10));
        assert_eq!(latest_state(&datagram), Some((0, 3)));
        refresh(&mut datagram, 700, 41);
        assert!(segments(&datagram).iter().all(|segment| segment.wnd == 700 && segment.una == 41));
        assert_eq!(data_numbers(&datagram), vec![9, 10]);
    }

    #[test]
    fn the_advertised_window_is_only_ever_lowered() {
        let mut datagram = segment(ACK, 900, 4, 3, 0);
        datagram.extend(segment(PUSH, 20, 9, 3, 10));
        limit_window(&mut datagram, 64);
        let found = segments(&datagram);
        assert_eq!((found[0].wnd, found[1].wnd), (64, 20));
    }

    #[test]
    fn a_number_is_done_only_once_the_other_side_has_it() {
        let now = Instant::now();
        let ms = Duration::from_millis;
        let mut speed = Speed::new(ms(50), 1024, now);
        assert_eq!(speed.fate(0), Fate::New);
        speed.on_sent(&data(1), 0, now);
        speed.on_sent(&data(3), 0, now);
        assert_eq!(speed.fate(0), Fate::Missed);
        assert_eq!(speed.fate(2), Fate::Missed);
        assert_eq!(speed.fate(1), Fate::InFlight);
        speed.on_sent(&data(0), 0, now + ms(5));
        assert_eq!(speed.fate(0), Fate::InFlight);
        speed.on_received(&segment(ACK, 1024, 3, 0, 0), now + ms(50));
        assert_eq!(speed.fate(3), Fate::Done);
        assert_eq!(speed.fate(0), Fate::InFlight);
        speed.on_received(&segment(ACK, 1024, 1, 2, 0), now + ms(55));
        assert_eq!((speed.fate(0), speed.fate(1)), (Fate::Done, Fate::Done));
        assert_eq!(speed.fate(2), Fate::Missed);
        assert_eq!(speed.fate(4), Fate::New);
    }

    #[test]
    fn a_resend_goes_out_only_after_a_later_packet_arrived_or_a_long_wait() {
        let now = Instant::now();
        let ms = Duration::from_millis;
        let mut speed = Speed::new(ms(230), 1024, now);
        speed.on_sent(&data(0), 0, now);
        assert!(!speed.resend_too_early(0, now + ms(200)));
        for sn in 1..=BUSY_SEGMENTS as u32 + 1 {
            speed.on_sent(&data(sn), 0, now + ms(100));
        }
        assert!(speed.resend_too_early(0, now + ms(200)));
        assert!(speed.resend_too_early(0, now + ms(300)));
        assert!(!speed.resend_too_early(0, now + ms(350)));
        speed.on_received(&segment(ACK, 1024, 1, 0, 0), now + ms(330));
        assert!(speed.sent.len() >= BUSY_SEGMENTS);
        assert!(!speed.resend_too_early(0, now + ms(331)));
    }

    #[test]
    fn packets_sent_at_the_same_moment_still_have_an_order() {
        let now = Instant::now();
        let mut speed = Speed::new(Duration::from_millis(230), 1024, now);
        for sn in 0..48 {
            speed.on_sent(&data(sn), 0, now);
        }
        assert!(speed.resend_too_early(0, now + Duration::from_millis(240)));
        speed.on_received(&segment(ACK, 1024, 5, 0, 0), now + Duration::from_millis(240));
        assert!(!speed.resend_too_early(0, now + Duration::from_millis(241)));
        assert!(speed.resend_too_early(7, now + Duration::from_millis(241)));
    }

    #[test]
    fn a_small_packet_on_an_idle_link_leaves_at_once() {
        let now = Instant::now();
        let mut speed = Speed::new(Duration::from_millis(230), 1024, now);
        assert!(speed.may_send(SEGMENT_BYTES, now));
        assert_eq!(speed.window() as usize, START_WINDOW);
    }

    #[test]
    fn heavy_loss_ends_the_startup_phase() {
        let now = Instant::now();
        let mut speed = Speed::new(Duration::from_millis(100), 1024, now);
        for sn in 0..20 {
            speed.on_sent(&data(sn), usize::MAX / 4, now);
        }
        for sn in 0..10 {
            speed.on_sent(&data(sn), usize::MAX / 4, now);
        }
        speed.on_received(&segment(ACK, 1024, 0, 0, 0), now + Duration::from_millis(100));
        assert_eq!(speed.phase, Phase::Drain);
    }

    struct Link {
        speed: Speed,
        now: Instant,
        sn: u32,
        bytes_per_sec: f64,
        rtt: Duration,
        busy_until: Instant,
        in_flight: VecDeque<(Instant, u32)>,
    }

    impl Link {
        fn new(bytes_per_sec: f64, rtt_ms: u64, seed_ms: u64) -> Link {
            let now = Instant::now();
            Link {
                speed: Speed::new(Duration::from_millis(seed_ms), 1024, now),
                now,
                sn: 0,
                bytes_per_sec,
                rtt: Duration::from_millis(rtt_ms),
                busy_until: now,
                in_flight: VecDeque::new(),
            }
        }

        fn run(&mut self, seconds: f64, step: Duration) {
            let until = self.now + Duration::from_secs_f64(seconds);
            while self.now < until {
                while self.speed.inflight + SEGMENT_BYTES <= self.speed.window() as usize * SEGMENT_BYTES
                    && self.speed.may_send(SEGMENT_BYTES, self.now)
                {
                    let packet = segment(PUSH, 1024, self.sn, 0, SEGMENT_BYTES - HEADER);
                    self.speed.on_sent(&packet, usize::MAX / 4, self.now);
                    let leaves = self.busy_until.max(self.now) + Duration::from_secs_f64(SEGMENT_BYTES as f64 / self.bytes_per_sec);
                    self.busy_until = leaves;
                    self.in_flight.push_back((leaves + self.rtt, self.sn));
                    self.sn += 1;
                }
                while self.in_flight.front().is_some_and(|(at, _)| *at <= self.now) {
                    let (_, sn) = self.in_flight.pop_front().unwrap();
                    self.speed.on_received(&segment(ACK, 1024, sn, 0, 0), self.now);
                }
                self.now += step;
            }
        }
    }

    #[test]
    fn the_rate_settles_near_the_link_speed_on_a_long_route() {
        let mut link = Link::new(750_000.0, 230, 230);
        link.run(12.0, Duration::from_millis(1));
        assert_eq!(link.speed.phase, Phase::Cruise);
        assert!((600_000.0..900_000.0).contains(&link.speed.btl_bw), "estimate {}", link.speed.btl_bw);
        let bdp_segments = 750_000.0 * 0.24 / SEGMENT_BYTES as f64;
        assert!((link.speed.window() as f64) < 3.0 * bdp_segments, "window {}", link.speed.window());
    }

    #[test]
    fn a_fast_short_route_opens_the_window_quickly() {
        let mut link = Link::new(40_000_000.0, 4, 4);
        link.run(1.0, Duration::from_micros(200));
        assert!(link.speed.btl_bw > 20_000_000.0, "estimate {}", link.speed.btl_bw);
    }

    #[test]
    fn a_first_round_trip_guess_that_is_too_low_does_not_shrink_the_link() {
        let mut link = Link::new(2_000_000.0, 230, 100);
        link.run(20.0, Duration::from_millis(1));
        assert!(link.speed.btl_bw > 1_400_000.0, "estimate {}", link.speed.btl_bw);
        assert!(link.speed.window() as usize > 4 * MIN_WINDOW, "window {}", link.speed.window());
        let mut link = Link::new(2_000_000.0, 230, 1);
        link.run(20.0, Duration::from_millis(1));
        assert!(link.speed.btl_bw > 1_400_000.0, "estimate {}", link.speed.btl_bw);
    }

    #[test]
    fn a_link_that_slows_down_keeps_its_true_round_trip() {
        let mut link = Link::new(2_000_000.0, 50, 50);
        link.run(10.0, Duration::from_millis(1));
        link.bytes_per_sec = 1_000_000.0;
        link.run(30.0, Duration::from_millis(1));
        assert!(link.speed.min_rtt < Duration::from_millis(70), "lowest round trip {:?}", link.speed.min_rtt);
        assert!((800_000.0..1_300_000.0).contains(&link.speed.btl_bw), "estimate {}", link.speed.btl_bw);
    }

    #[test]
    fn a_route_that_gets_slower_recovers_its_speed() {
        let mut link = Link::new(2_000_000.0, 20, 20);
        link.run(5.0, Duration::from_millis(1));
        link.rtt = Duration::from_millis(60);
        link.run(25.0, Duration::from_millis(1));
        assert!(link.speed.btl_bw > 1_400_000.0, "estimate {}", link.speed.btl_bw);
    }
}
