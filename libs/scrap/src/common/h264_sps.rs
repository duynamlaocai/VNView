const NAL_TYPE_SPS: u8 = 7;
const HIGH_PROFILES: [u32; 13] = [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135];
const MAX_EXP_GOLOMB_LEADING_ZEROS: u32 = 31;

struct BitReader {
    rbsp: Vec<u8>,
    pos: usize,
}

impl BitReader {
    fn bit(&mut self) -> Option<u32> {
        let byte = *self.rbsp.get(self.pos / 8)?;
        let bit = (byte >> (7 - self.pos % 8)) & 1;
        self.pos += 1;
        Some(bit as u32)
    }

    fn flag(&mut self) -> Option<bool> {
        self.bit().map(|b| b == 1)
    }

    fn bits(&mut self, count: u32) -> Option<u32> {
        let mut value = 0;
        for _ in 0..count {
            value = (value << 1) | self.bit()?;
        }
        Some(value)
    }

    fn ue(&mut self) -> Option<u32> {
        let mut leading_zeros = 0;
        while self.bit()? == 0 {
            leading_zeros += 1;
            if leading_zeros > MAX_EXP_GOLOMB_LEADING_ZEROS {
                return None;
            }
        }
        let value = (1u64 << leading_zeros) - 1 + self.bits(leading_zeros)? as u64;
        (value <= u32::MAX as u64).then(|| value as u32)
    }

    fn se(&mut self) -> Option<i64> {
        let code = self.ue()? as i64;
        Some(if code % 2 == 1 { (code + 1) / 2 } else { -code / 2 })
    }
}

struct BitWriter {
    bytes: Vec<u8>,
    len: usize,
}

impl BitWriter {
    fn bit(&mut self, bit: u32) {
        if self.len % 8 == 0 {
            self.bytes.push(0);
        }
        if bit != 0 {
            *self.bytes.last_mut().unwrap() |= 0x80 >> (self.len % 8);
        }
        self.len += 1;
    }

    fn ue(&mut self, value: u32) {
        let code = value as u64 + 1;
        let width = 64 - code.leading_zeros();
        for _ in 1..width {
            self.bit(0);
        }
        for i in (0..width).rev() {
            self.bit(((code >> i) & 1) as u32);
        }
    }

    fn finish(mut self) -> Vec<u8> {
        self.bit(1);
        self.bytes
    }
}

fn remove_emulation_prevention(escaped: &[u8]) -> Vec<u8> {
    let mut rbsp = Vec::with_capacity(escaped.len());
    let mut zeros = 0;
    for &byte in escaped {
        if zeros >= 2 && byte == 3 {
            zeros = 0;
            continue;
        }
        rbsp.push(byte);
        zeros = if byte == 0 { zeros + 1 } else { 0 };
    }
    rbsp
}

fn add_emulation_prevention(rbsp: &[u8]) -> Vec<u8> {
    let mut escaped = Vec::with_capacity(rbsp.len() + 4);
    let mut zeros = 0;
    for &byte in rbsp {
        if zeros >= 2 && byte <= 3 {
            escaped.push(3);
            zeros = 0;
        }
        escaped.push(byte);
        zeros = if byte == 0 { zeros + 1 } else { 0 };
    }
    escaped
}

fn skip_scaling_list(r: &mut BitReader, size: usize) -> Option<()> {
    let mut last_scale = 8i64;
    let mut next_scale = 8i64;
    for _ in 0..size {
        if next_scale != 0 {
            next_scale = (last_scale + r.se()? + 256) % 256;
        }
        if next_scale != 0 {
            last_scale = next_scale;
        }
    }
    Some(())
}

fn skip_hrd_parameters(r: &mut BitReader) -> Option<()> {
    let cpb_count = r.ue()? as u64 + 1;
    if cpb_count > 32 {
        return None;
    }
    r.bits(8)?;
    for _ in 0..cpb_count {
        r.ue()?;
        r.ue()?;
        r.bit()?;
    }
    r.bits(20)?;
    Some(())
}

fn skip_vui_until_bitstream_restriction(r: &mut BitReader) -> Option<()> {
    if r.flag()? && r.bits(8)? == 255 {
        r.bits(32)?;
    }
    if r.flag()? {
        r.bit()?;
    }
    if r.flag()? {
        r.bits(4)?;
        if r.flag()? {
            r.bits(24)?;
        }
    }
    if r.flag()? {
        r.ue()?;
        r.ue()?;
    }
    if r.flag()? {
        r.bits(32)?;
        r.bits(32)?;
        r.bit()?;
    }
    let nal_hrd = r.flag()?;
    if nal_hrd {
        skip_hrd_parameters(r)?;
    }
    let vcl_hrd = r.flag()?;
    if vcl_hrd {
        skip_hrd_parameters(r)?;
    }
    if nal_hrd || vcl_hrd {
        r.bit()?;
    }
    r.bit()?;
    Some(())
}

pub fn sps_without_reordering(sps_nal: &[u8]) -> Option<Vec<u8>> {
    let (&header, escaped) = sps_nal.split_first()?;
    if header & 0x1f != NAL_TYPE_SPS {
        return None;
    }
    let mut r = BitReader {
        rbsp: remove_emulation_prevention(escaped),
        pos: 0,
    };
    let profile_idc = r.bits(8)?;
    r.bits(16)?;
    r.ue()?;
    if HIGH_PROFILES.contains(&profile_idc) {
        let chroma_format_idc = r.ue()?;
        if chroma_format_idc == 3 {
            r.bit()?;
        }
        r.ue()?;
        r.ue()?;
        r.bit()?;
        if r.flag()? {
            let list_count = if chroma_format_idc == 3 { 12 } else { 8 };
            for i in 0..list_count {
                if r.flag()? {
                    skip_scaling_list(&mut r, if i < 6 { 16 } else { 64 })?;
                }
            }
        }
    }
    r.ue()?;
    match r.ue()? {
        0 => {
            r.ue()?;
        }
        1 => {
            r.bit()?;
            r.se()?;
            r.se()?;
            let cycle_len = r.ue()?;
            if cycle_len > 255 {
                return None;
            }
            for _ in 0..cycle_len {
                r.se()?;
            }
        }
        _ => {}
    }
    let max_num_ref_frames = r.ue()?;
    r.bit()?;
    r.ue()?;
    r.ue()?;
    if !r.flag()? {
        r.bit()?;
    }
    r.bit()?;
    if r.flag()? {
        for _ in 0..4 {
            r.ue()?;
        }
    }
    let vui_flag_pos = r.pos;
    let vui_present = r.flag()?;
    let kept_bits = if vui_present {
        skip_vui_until_bitstream_restriction(&mut r)?;
        let restriction_flag_pos = r.pos;
        if r.flag()? {
            return None;
        }
        restriction_flag_pos
    } else {
        vui_flag_pos
    };

    let mut w = BitWriter {
        bytes: Vec::with_capacity(r.rbsp.len() + 8),
        len: 0,
    };
    let mut copy = BitReader {
        rbsp: r.rbsp,
        pos: 0,
    };
    for _ in 0..kept_bits {
        w.bit(copy.bit()?);
    }
    if !vui_present {
        w.bit(1);
        for _ in 0..8 {
            w.bit(0);
        }
    }
    w.bit(1);
    w.bit(1);
    w.ue(2);
    w.ue(1);
    w.ue(15);
    w.ue(15);
    w.ue(0);
    w.ue(max_num_ref_frames.max(1));

    let mut out = vec![header];
    out.extend(add_emulation_prevention(&w.finish()));
    Some(out)
}

fn next_start_code(data: &[u8], from: usize) -> Option<usize> {
    data.get(from..)?
        .windows(3)
        .position(|w| w == [0, 0, 1])
        .map(|p| from + p)
}

pub fn annexb_without_reordering(annexb: &[u8]) -> Option<Vec<u8>> {
    let mut replacements = Vec::new();
    let mut code = next_start_code(annexb, 0)?;
    loop {
        let start = code + 3;
        let next = next_start_code(annexb, start);
        let mut end = next.unwrap_or(annexb.len());
        while end > start && annexb[end - 1] == 0 {
            end -= 1;
        }
        let nal = &annexb[start..end];
        match nal.first().map(|h| h & 0x1f) {
            Some(1..=5) => break,
            Some(NAL_TYPE_SPS) => {
                if let Some(sps) = sps_without_reordering(nal) {
                    replacements.push((start, end, sps));
                }
            }
            _ => {}
        }
        match next {
            Some(n) => code = n,
            None => break,
        }
    }
    if replacements.is_empty() {
        return None;
    }
    let mut out = Vec::with_capacity(annexb.len() + 16 * replacements.len());
    let mut pos = 0;
    for (start, end, sps) in replacements {
        out.extend_from_slice(&annexb[pos..start]);
        out.extend_from_slice(&sps);
        pos = end;
    }
    out.extend_from_slice(&annexb[pos..]);
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    const MAIN_SPS_WITHOUT_VUI: [u8; 11] =
        [0x27, 0x4d, 0x00, 0x28, 0xab, 0x40, 0x3c, 0x01, 0x13, 0xf2, 0xa0];

    struct ParsedSps {
        width_mbs: u32,
        height_map_units: u32,
        crop_bottom: u32,
        max_num_ref_frames: u32,
        bitstream_restriction: Option<(u32, u32)>,
    }

    fn parse_main(sps_nal: &[u8]) -> ParsedSps {
        let mut r = BitReader {
            rbsp: remove_emulation_prevention(&sps_nal[1..]),
            pos: 0,
        };
        assert_eq!(r.bits(8), Some(77));
        r.bits(16).unwrap();
        r.ue().unwrap();
        r.ue().unwrap();
        assert_eq!(r.ue(), Some(0));
        r.ue().unwrap();
        let max_num_ref_frames = r.ue().unwrap();
        r.bit().unwrap();
        let width_mbs = r.ue().unwrap() + 1;
        let height_map_units = r.ue().unwrap() + 1;
        assert_eq!(r.flag(), Some(true));
        r.bit().unwrap();
        let mut crop_bottom = 0;
        if r.flag().unwrap() {
            r.ue().unwrap();
            r.ue().unwrap();
            r.ue().unwrap();
            crop_bottom = r.ue().unwrap();
        }
        let mut bitstream_restriction = None;
        if r.flag().unwrap() {
            skip_vui_until_bitstream_restriction(&mut r).unwrap();
            if r.flag().unwrap() {
                r.bit().unwrap();
                r.ue().unwrap();
                r.ue().unwrap();
                r.ue().unwrap();
                r.ue().unwrap();
                bitstream_restriction = Some((r.ue().unwrap(), r.ue().unwrap()));
            }
        }
        assert_eq!(r.bit(), Some(1));
        ParsedSps {
            width_mbs,
            height_map_units,
            crop_bottom,
            max_num_ref_frames,
            bitstream_restriction,
        }
    }

    #[test]
    fn adds_no_reordering_to_sps_without_vui() {
        let out = sps_without_reordering(&MAIN_SPS_WITHOUT_VUI).unwrap();
        let before = parse_main(&MAIN_SPS_WITHOUT_VUI);
        let after = parse_main(&out);
        assert_eq!(before.bitstream_restriction, None);
        assert_eq!(after.width_mbs, 120);
        assert_eq!(after.height_map_units, 68);
        assert_eq!(after.crop_bottom, 4);
        assert_eq!(after.max_num_ref_frames, before.max_num_ref_frames);
        assert_eq!(after.bitstream_restriction, Some((0, 1)));
    }

    #[test]
    fn leaves_sps_that_already_states_reordering() {
        let out = sps_without_reordering(&MAIN_SPS_WITHOUT_VUI).unwrap();
        assert_eq!(sps_without_reordering(&out), None);
    }

    #[test]
    fn keeps_existing_vui_fields() {
        let mut w = BitWriter {
            bytes: Vec::new(),
            len: 0,
        };
        let mut r = BitReader {
            rbsp: remove_emulation_prevention(&MAIN_SPS_WITHOUT_VUI[1..]),
            pos: 0,
        };
        const VUI_FLAG_POS: usize = 73;
        for _ in 0..VUI_FLAG_POS {
            w.bit(r.bit().unwrap());
        }
        assert_eq!(r.bit(), Some(0));
        w.bit(1);
        w.bit(0);
        w.bit(0);
        w.bit(1);
        for b in [1, 0, 1, 1] {
            w.bit(b);
        }
        w.bit(1);
        for byte in [1u32, 1, 1] {
            for i in (0..8).rev() {
                w.bit((byte >> i) & 1);
            }
        }
        for _ in 0..6 {
            w.bit(0);
        }
        let mut sps = vec![MAIN_SPS_WITHOUT_VUI[0]];
        sps.extend(add_emulation_prevention(&w.finish()));

        let out = sps_without_reordering(&sps).unwrap();
        let mut r = BitReader {
            rbsp: remove_emulation_prevention(&out[1..]),
            pos: 0,
        };
        let mut original = BitReader {
            rbsp: remove_emulation_prevention(&sps[1..]),
            pos: 0,
        };
        for _ in 0..VUI_FLAG_POS + 1 + 3 + 4 + 1 + 24 + 5 {
            assert_eq!(r.bit(), original.bit());
        }
        assert_eq!(parse_main(&out).bitstream_restriction, Some((0, 1)));
    }

    #[test]
    fn rewrites_sps_inside_a_key_frame_only() {
        let pps = [0x28, 0xee, 0x3c, 0x80];
        let sei = [0x06, 0x05, 0x01, 0x00, 0x80];
        let idr = [0x25, 0xb8, 0x00, 0x00, 0x03, 0x00, 0x10];
        let mut key = Vec::new();
        for nal in [&MAIN_SPS_WITHOUT_VUI[..], &pps, &sei, &idr] {
            key.extend_from_slice(&[0, 0, 0, 1]);
            key.extend_from_slice(nal);
        }
        let out = annexb_without_reordering(&key).unwrap();
        let new_sps = sps_without_reordering(&MAIN_SPS_WITHOUT_VUI).unwrap();
        let mut expected = vec![0, 0, 0, 1];
        expected.extend_from_slice(&new_sps);
        for nal in [&pps[..], &sei, &idr] {
            expected.extend_from_slice(&[0, 0, 0, 1]);
            expected.extend_from_slice(nal);
        }
        assert_eq!(out, expected);
        assert_eq!(annexb_without_reordering(&out), None);

        let p_frame = [0, 0, 0, 1, 0x21, 0xe1, 0x04, 0x46];
        assert_eq!(annexb_without_reordering(&p_frame), None);
    }

    #[test]
    fn rejects_broken_input() {
        assert_eq!(sps_without_reordering(&[]), None);
        assert_eq!(sps_without_reordering(&[0x28, 0xee]), None);
        assert_eq!(sps_without_reordering(&MAIN_SPS_WITHOUT_VUI[..6]), None);
        assert_eq!(annexb_without_reordering(&[1, 2, 3]), None);
        assert_eq!(annexb_without_reordering(&[0, 0, 1]), None);
    }

    #[test]
    fn emulation_prevention_round_trips() {
        let rbsp = [0, 0, 0, 0, 0, 1, 0, 0, 2, 0, 0, 3, 5];
        let escaped = add_emulation_prevention(&rbsp);
        assert_eq!(escaped, [0, 0, 3, 0, 0, 3, 0, 1, 0, 0, 3, 2, 0, 0, 3, 3, 5]);
        assert_eq!(remove_emulation_prevention(&escaped), rbsp);
    }
}
