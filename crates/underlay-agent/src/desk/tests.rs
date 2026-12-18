use super::*;

#[test]
fn media_reads_the_macs_fields() {
    let b = Bridge::new("media", "playing\0Song\0Band\0Album\x00200000000\x005000000\0Spotify");
    let m = Media::from(&b).unwrap();
    assert!(m.playing && m.title == "Song" && m.artist == "Band" && m.length_us == 200_000_000);
    assert!(m.position() >= 5_000_000 && m.position() <= 200_000_000);
    assert_eq!(m.status(), "Playing");
    assert!(m.metadata().contains_key("xesam:artist"));
    assert!(Media::from(&Bridge::new("media", "none")).is_none());
    assert!(Media::from(&Bridge::new("media", "")).is_none());
}

#[test]
fn mac_notice_keeps_the_icon_whole() {
    let icon = [0x89, b'P', b'N', b'G', 0, 0, 1, 0];
    let mut data = b"Slack\0Ada\0Lunch?\nAt noon\0com.tinyspeck.slackmacgap\0".to_vec();
    data.extend_from_slice(&icon);
    let notice = MacNotice::parse(&data).unwrap();
    assert_eq!((notice.app, notice.summary, notice.body), ("Slack", "Ada", "Lunch?\nAt noon"));
    assert_eq!((notice.bundle, notice.icon), ("com.tinyspeck.slackmacgap", &icon[..]));
    assert!(MacNotice::parse(b"Slack\0Ada\0Lunch?").is_none());
}
