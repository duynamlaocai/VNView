pub const OPTION_DEFAULT_VIEW_STYLE: &str = "default-view-style";
pub const OPTION_VIEW_STYLE_PICKED: &str = "view-style-picked";

pub fn is_view_style(value: &str) -> bool {
    matches!(value, "original" | "shrink" | "stretch" | "adaptive")
}

pub fn effective(stored: &str, picked: bool, default: &str) -> String {
    let follows_default = !picked && (stored.is_empty() || stored == "shrink");
    if follows_default && is_view_style(default) {
        default.to_owned()
    } else {
        stored.to_owned()
    }
}

#[cfg(test)]
mod tests {
    use super::effective;

    #[test]
    fn no_default_keeps_todays_behaviour() {
        for stored in ["", "shrink", "original", "stretch", "adaptive"] {
            assert_eq!(effective(stored, false, ""), stored);
            assert_eq!(effective(stored, true, ""), stored);
        }
        assert_eq!(effective("shrink", false, "bogus"), "shrink");
    }

    #[test]
    fn devices_without_their_own_pick_follow_the_default() {
        assert_eq!(effective("shrink", false, "stretch"), "stretch");
        assert_eq!(effective("", false, "stretch"), "stretch");
        assert_eq!(effective("shrink", false, "original"), "original");
    }

    #[test]
    fn an_earlier_pick_other_than_the_old_default_is_kept() {
        assert_eq!(effective("original", false, "stretch"), "original");
        assert_eq!(effective("stretch", false, "original"), "stretch");
        assert_eq!(effective("adaptive", false, "stretch"), "adaptive");
    }

    #[test]
    fn a_pick_in_the_session_is_remembered() {
        assert_eq!(effective("shrink", true, "stretch"), "shrink");
        assert_eq!(effective("original", true, "stretch"), "original");
    }

    #[test]
    fn new_devices_follow_every_later_default_change() {
        let stored_for_new_device = "shrink";
        assert_eq!(effective(stored_for_new_device, false, "stretch"), "stretch");
        assert_eq!(effective(stored_for_new_device, false, "shrink"), "shrink");
        assert_eq!(effective(stored_for_new_device, false, "original"), "original");
    }
}
