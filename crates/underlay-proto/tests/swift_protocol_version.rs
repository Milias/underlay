const SWIFT_PROTOCOL: &str = include_str!("../../../host/Sources/Underlay/Protocol.swift");

#[test]
fn the_app_speaks_the_control_protocol_underlayd_speaks() {
    let declaration = "static let version: UInt32 = ";
    let swift_version: u32 = SWIFT_PROTOCOL
        .lines()
        .find_map(|line| line.trim().strip_prefix(declaration))
        .expect("Protocol.swift declares the control protocol's version")
        .parse()
        .expect("the version is a number");
    assert_eq!(swift_version, underlay_proto::VERSION);
}
