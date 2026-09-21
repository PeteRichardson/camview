//
//  main.swift
//  StreamdeckLauncher
//
//  A tiny app whose only job is to run `camview show <liveview>` and exit, so an Elgato
//  Stream Deck button can switch a viewport. The Stream Deck can launch an app but can't
//  pass it arguments, so there is one .app per liveview.
//
//  Rather than compiling one binary per liveview, a single binary is copied to N names and
//  derives the liveview from its own executable name — see Scripts/build-launchers.sh.
//

import Foundation
import os

let log = Logger(subsystem: "com.peterichardson.camview", category: "streamdeck-launcher")

/// The liveview name, from an explicit argument if given, otherwise from this executable's
/// own filename. `camview show` matches liveview names case-insensitively, so an executable
/// named `driveway180` selects the `Driveway180` liveview with no lookup table to keep in
/// sync.
///
/// The argument exists because the derived name is only meaningful for a *copy* the build
/// script made: running the build product directly asks for a liveview called
/// `StreamdeckLauncher`, which no controller has. It makes the binary testable without
/// building a bundle first.
///
/// `lastPathComponent` without `deletingPathExtension()`: the copies have no extension, so
/// stripping one only ever removed a real part of the name — a liveview called `Deck.2`
/// arrived at `camview` as `Deck`.
let target =
    CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent

/// Hardcoded because a Stream Deck-launched app doesn't inherit the user's `$PATH`.
let camview = FileManager.default
    .homeDirectoryForCurrentUser
    .appendingPathComponent("bin/camview")

/// How long to wait before the one retry below. Long enough to cover the time it takes to
/// read a permission dialog and click Allow; short enough that a button naming a liveview
/// that doesn't exist still gives up promptly.
let retryDelay: TimeInterval = 5

/// Runs `camview show <target>` once. Returns its exit status, or nil if camview never
/// started at all.
func runCamview() -> Int32? {
    let process = Process()
    process.executableURL = camview
    process.arguments = ["show", target]
    process.standardOutput = nil
    process.standardError = nil
    process.standardInput = nil

    do {
        log.log("> \(camview.path, privacy: .public) show \(target, privacy: .public)")
        try process.run()

        // Wait, so the three outcomes are distinguishable in Console.app. Previously the log
        // recorded only that camview had been *started*, which reads identically whether the
        // viewport switched or the liveview name doesn't exist — the case a dead button
        // actually produces.
        //
        // This used to return immediately so the button would "feel instant". It still does:
        // the launcher has no UI and no Dock icon, so waiting delays nothing a user can see,
        // only this process's own exit.
        process.waitUntilExit()
        return process.terminationStatus
    } catch {
        // Distinct from a non-zero status: camview never started at all, usually because
        // ~/bin/camview isn't installed.
        log.error(
            "Failed to launch \(camview.path, privacy: .public): \(error.localizedDescription, privacy: .public)"
        )
        return nil
    }
}

if let status = runCamview(), status != 0 {
    // Try once more. The failure this exists for is macOS Local Network privacy: the first
    // time a bundle asks to reach the console, macOS puts a dialog on screen and refuses the
    // connection *while it waits for an answer*. camview makes one request and exits in
    // about 130ms, long before anyone can click Allow, so without this the button that
    // raised the dialog is also the one press guaranteed to do nothing.
    //
    // A long-lived app would never notice — it would see the policy change and reconnect.
    // This launcher has no second chance unless it makes one.
    //
    // It costs a doomed button one extra round trip. That is the cheaper mistake: a button
    // naming a liveview that doesn't exist is a typo in VIEWS, fixed once, and the log below
    // still names it.
    log.log(
        "camview show \(target, privacy: .public) failed (exit \(status, privacy: .public)); retrying in \(retryDelay, privacy: .public)s"
    )
    Thread.sleep(forTimeInterval: retryDelay)

    if let retryStatus = runCamview(), retryStatus != 0 {
        log.error(
            "camview show \(target, privacy: .public) failed again (exit \(retryStatus, privacy: .public)). Is '\(target, privacy: .public)' a liveview name? Try: camview list liveviews. If macOS asked for Local Network permission, check System Settings > Privacy & Security > Local Network."
        )
    }
}
