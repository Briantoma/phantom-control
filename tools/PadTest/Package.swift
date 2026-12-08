// swift-tools-version:5.9
// Self-check of the iPad model (iPad/PhantomPad/PadModel.swift) on the Mac, no simulator needed.
// Start Phantom Control (debug build), click Demo, then:  cd tools/PadTest && swift run PadTest "$(mktemp -d)"
// It shares ranges with the Mac app on 127.0.0.1:8989, plays, changes settings and saves two ranges.
import PackageDescription
let package = Package(name: "PadTest", platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../..")],
    targets: [.executableTarget(name: "PadTest", dependencies: [.product(name: "PhantomCore", package: "phantom-control")])])
