import Cocoa
import CoreAudio
import ServiceManagement

// DuckFree by sudoresolve (https://github.com/sudoresolve) - MIT License.
// Build with `-D DIAGNOSTICS` (./build.sh --diagnostics) to include the diagnostics menu and logging.

// DuckFree: a per-app volume mixer for the menu bar.
// Uses Core AudioProcess taps (macOS 14.2+): the chosen app's audio is captured,
// muted at its source, and replayed to the current default output at your gain.

// MARK: - Core Audio helpers

let sysObj = AudioObjectID(kAudioObjectSystemObject)

func addr(_ sel: AudioObjectPropertySelector,
          _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func stringProp(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
    var a = addr(sel)
    var cf: Unmanaged<CFString>? = nil
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &cf) == noErr,
          let s = cf?.takeRetainedValue() else { return nil }
    return s as String
}

func u32Prop(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> UInt32? {
    var a = addr(sel)
    var v: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : nil
}

func defaultOutputID() -> AudioDeviceID {
    var a = addr(kAudioHardwarePropertyDefaultOutputDevice)
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(sysObj, &a, 0, nil, &size, &id)
    return id
}

func routeSignature() -> String {
    let id = defaultOutputID()
    var a = addr(kAudioDevicePropertyNominalSampleRate)
    var rate: Float64 = 0
    var size = UInt32(MemoryLayout<Float64>.size)
    AudioObjectGetPropertyData(id, &a, 0, nil, &size, &rate)
    return "\(id)@\(rate)"
}

// MARK: - Finding apps that make sound

struct AudioProc { let obj: AudioObjectID; let pid: pid_t; let bundleID: String }
struct AppGroup { let key: String; let name: String; var procs: [AudioObjectID] }

func audioProcesses() -> [AudioProc] {
    var a = addr(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(sysObj, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(sysObj, &a, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.compactMap { id in
        guard let pid = u32Prop(id, kAudioProcessPropertyPID).map({ pid_t(bitPattern: $0) }),
              pid != getpid() else { return nil }
        return AudioProc(obj: id, pid: pid, bundleID: stringProp(id, kAudioProcessPropertyBundleID) ?? "")
    }
}

func isRunningInput(_ obj: AudioObjectID) -> Bool {
    (u32Prop(obj, kAudioProcessPropertyIsRunningInput) ?? 0) != 0
}

func isRunningOutput(_ p: AudioProc) -> Bool {
    (u32Prop(p.obj, kAudioProcessPropertyIsRunningOutput) ?? 0) != 0
}

func parentPID(of pid: pid_t) -> pid_t? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    return info.kp_eproc.e_ppid
}

// Helper processes (browser tabs, GPU processes) are folded into their parent app.
func owningApp(_ pid: pid_t) -> NSRunningApplication? {
    var p = pid
    for _ in 0..<6 {
        if let a = NSRunningApplication(processIdentifier: p), a.activationPolicy == .regular { return a }
        guard let pp = parentPID(of: p), pp > 1 else { return nil }
        p = pp
    }
    return nil
}

// System daemons that make sound on behalf of an app the user knows by another name.
let friendlyNames: [String: String] = [
    "com.apple.mediaremoted": "Now Playing",
    // CoreSpeech is the system speech service behind Siri, Dictation and Voice Control.
    "com.apple.CoreSpeech": "Siri & Dictation",
    "com.apple.assistantd": "Siri & Dictation",
    "com.apple.Siri": "Siri & Dictation",
    "com.apple.sirittsd": "Siri & Dictation",
    "com.apple.replayd": "Screen Recording",
    "com.apple.cmio.ContinuityCaptureAgent": "Continuity Camera",
    "com.apple.accessibility.heard": "VoiceOver / Accessibility",
    "systemsoundserverd": "System Sounds",
    "com.apple.PowerChime": "System Sounds",
]

func isFaceTimeProcess(_ bundleID: String) -> Bool {
    bundleID == "com.apple.avconferenced" || bundleID == "com.apple.TelephonyUtilities"
        || bundleID.lowercased().hasPrefix("com.apple.facetime")
}

func group(_ procs: [AudioProc]) -> [AppGroup] {
    var groups: [String: AppGroup] = [:]
    for p in procs {
        let key: String, name: String
        if isFaceTimeProcess(p.bundleID) {
            // FaceTime's audio moves between its app and its background daemon during a call
            // (for example around screen shares), so they must be one entry.
            key = "facetime"; name = "FaceTime"
        } else if let app = owningApp(p.pid) {
            key = "app:\(app.processIdentifier)"
            name = app.localizedName ?? p.bundleID
        } else if p.bundleID.hasPrefix("com.apple.WebKit") {
            key = "webkit"; name = "Safari / WebKit"
        } else if let friendly = friendlyNames[p.bundleID] {
            key = "name:\(friendly)"; name = friendly
        } else {
            key = "bundle:\(p.bundleID.isEmpty ? String(p.pid) : p.bundleID)"
            name = p.bundleID.split(separator: ".").last.map(String.init) ?? "Process \(p.pid)"
        }
        groups[key, default: AppGroup(key: key, name: name, procs: [])].procs.append(p.obj)
    }
    return groups.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
}

// Gentle limiter. `ceiling` is the loudest level the signal may reach before macOS applies its
// own attenuation: 1.0 normally, or the call-duck boost while a call is active (macOS ducks the
// boosted signal back below full scale, so the limiter must not cap it at 1.0).
@inline(__always) func softLimit(_ x: Float, ceiling c: Float) -> Float {
    let t: Float = 0.8 * c
    let a = abs(x)
    if a <= t { return x }
    let r = c - t
    let o = t + r * tanhf((a - t) / r)
    return x < 0 ? -o : o
}

// MARK: - One tapped app

final class AppTap {
    let procs: [AudioObjectID]
    let gain = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    let boost = UnsafeMutablePointer<Float>.allocate(capacity: 1)   // call-duck compensation (linear)
    let createdAt = Date()
    let stats: UnsafeMutablePointer<Int> = {
        let p = UnsafeMutablePointer<Int>.allocate(capacity: 6); p.initialize(repeating: 0, count: 6); return p
    }()
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?

    init?(procs: [AudioObjectID], outputUID: String, gain g: Float, boost b: Float = 1, error: inout String) {
        self.procs = procs
        gain.initialize(to: g)
        boost.initialize(to: b)

        let tapDesc = CATapDescription(stereoMixdownOfProcesses: procs)
        tapDesc.uuid = UUID()
        tapDesc.muteBehavior = .mutedWhenTapped
        tapDesc.isPrivate = true
        tapDesc.name = "DuckFree"

        var st = AudioHardwareCreateProcessTap(tapDesc, &tapID)
        guard st == noErr else {
            error = "Could not tap audio (error \(st)). Allow DuckFree under System Settings > Privacy & Security > Screen & System Audio Recording."
            dlog("CreateProcessTap failed: \(st)")
            return nil
        }
        dlog("tap created id=\(tapID) procs=\(procs)")

        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "DuckFree Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: tapDesc.uuid.uuidString,
            ]],
        ]
        st = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &aggID)
        guard st == noErr else {
            error = "Could not create tap device (error \(st))."
            dlog("CreateAggregateDevice failed: \(st)")
            AudioHardwareDestroyProcessTap(tapID); tapID = AudioObjectID(kAudioObjectUnknown); return nil
        }
        dlog("aggregate created id=\(aggID) output=\(outputUID)")

        let gainPtr = gain
        let boostPtr = boost
        let st6 = stats
        var gCur = g          // smoothed user gain
        var bCur = b          // smoothed duck boost: eases in slowly, drops quickly
        let block: AudioDeviceIOBlock = { _, inData, _, outData, _ in
            let g = gainPtr.pointee
            let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            let outs = UnsafeMutableAudioBufferListPointer(outData)
            st6[0] += 1; st6[1] = ins.count; st6[3] = outs.count
            // The tap's stream is the LAST input stream (device inputs, if any, come first).
            guard let ib = ins.last, let src = ib.mData?.assumingMemoryBound(to: Float.self) else {
                for ob in outs { if let d = ob.mData { memset(d, 0, Int(ob.mDataByteSize)) } }
                return
            }
            let inCh = Int(ib.mNumberChannels)
            st6[2] = inCh
            let inFloats = Int(ib.mDataByteSize) / MemoryLayout<Float>.size
            var peak: Float = 0
            for (i, ob) in outs.enumerated() {
                guard let dst = ob.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let outCh = Int(ob.mNumberChannels)
                memset(dst, 0, Int(ob.mDataByteSize))
                if i == 0 { st6[4] = outCh }
                guard i == 0, outCh > 0, inCh > 0 else { continue }
                let outFloats = Int(ob.mDataByteSize) / MemoryLayout<Float>.size
                let frames = min(outFloats / outCh, inFloats / inCh)
                let ch = min(inCh, outCh)
                let gTarget = gainPtr.pointee, bTarget = boostPtr.pointee
                for f in 0..<frames {
                    gCur += (gTarget - gCur) * 0.002
                    bCur += (bTarget - bCur) * (bTarget > bCur ? 0.00007 : 0.0008)
                    let eff = gCur * bCur
                    for c in 0..<ch {
                        let s = src[f * inCh + c]
                        peak = max(peak, abs(s))
                        var y = s * eff
                        if eff > 1 { y = softLimit(y, ceiling: max(bCur, 1)) }
                        dst[f * outCh + c] = y
                    }
                }
            }
            st6[5] = max(st6[5], Int(peak * 1000))
        }
        st = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil, block)
        if st == noErr, let pid = procID { st = AudioDeviceStart(aggID, pid) }
        guard st == noErr else {
            error = "Could not start playback (error \(st))."
            dlog("IOProc/Start failed: \(st)")
            teardown(); return nil
        }
        dlog("IO started")
    }

    var statsText: String {
        "calls=\(stats[0]) inBufs=\(stats[1]) inCh=\(stats[2]) outBufs=\(stats[3]) outCh=\(stats[4]) peakIn=\(Double(stats[5]) / 1000)"
    }

    func teardown() {
        if let pid = procID { AudioDeviceStop(aggID, pid); AudioDeviceDestroyIOProcID(aggID, pid); procID = nil }
        if aggID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggID); aggID = AudioObjectID(kAudioObjectUnknown) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID); tapID = AudioObjectID(kAudioObjectUnknown) }
    }

    deinit { teardown(); gain.deallocate(); boost.deallocate(); stats.deallocate() }
}

// MARK: - Logging

#if DIAGNOSTICS
var logLines: [String] = []
func dlog(_ s: String) {
    let line = "\(Date()) \(s)"
    NSLog("DuckFree: %@", s)
    DispatchQueue.main.async { logLines.append(line); if logLines.count > 60 { logLines.removeFirst() } }
}
#else
@inline(__always) func dlog(_ s: @autoclosure () -> String) {}
#endif

// MARK: - Menu UI

var sliderDragging = false   // true while a slider is being dragged; the list must not rebuild then

final class GainSlider: NSSlider {
    override func mouseDown(with event: NSEvent) {
        sliderDragging = true
        super.mouseDown(with: event)   // returns when the mouse is released
        sliderDragging = false
    }
    var key = ""
    var valueLabel: NSTextField?
    var appGroup: AppGroup?
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var taps: [String: AppTap] = [:]
    var gains: [String: Float] = [:]

    func applicationDidFinishLaunching(_ n: Notification) {
        item.button?.image = NSImage(systemSymbolName: "slider.vertical.3", accessibilityDescription: "DuckFree")
        let m = NSMenu(); m.delegate = self; item.menu = m
        // .common mode so the timer also fires while the menu is open (event-tracking mode)
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        refreshFaceTimeProcs()
        let c = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.callTick() }
        RunLoop.main.add(c, forMode: .common)
        callTimer = c
    }

    func applicationWillTerminate(_ n: Notification) { resetAll() }

    var menuOpen = false
    var shownSignature: [String] = []
    var timer: Timer?

    // Only apps that are playing sound right now. Other audio-rerouting tools
    // (e.g. Unduck) are left out: tapping them silences everything.
    func visibleGroups() -> [AppGroup] {
        let procs = audioProcesses().filter { !$0.bundleID.lowercased().contains("unduck") }
        let playing = Set(procs.filter(isRunningOutput).map { $0.obj })
        // group ALL of an app's audio processes (so helpers that start later are covered),
        // but only list apps that are playing sound right now
        let userObjs = Set(procs.filter(isUserApp).map { $0.obj })
        var out = group(procs).filter {
            $0.procs.contains(where: playing.contains) && (isCallKey($0.key) || $0.procs.contains(where: userObjs.contains))
        }
        if !showFaceTime { out.removeAll { isCallKey($0.key) } }
        if callActive, let o = taps[othersKey] {
            out.append(AppGroup(key: othersKey, name: "Everything else (during call)", procs: o.procs))
        }
        return out
    }

    var showFaceTime = UserDefaults.standard.bool(forKey: "showFaceTime")

    // FaceTime duck compensation. While a FaceTime call is active, macOS lowers every other
    // app by roughly 20-30 dB. DuckFree mutes those apps' direct audio, replays it boosted by
    // `duckBoostDB`, and macOS's own attenuation then brings it back to a normal level.
    let othersKey = "others"
    var duckBoostDB: Float = (UserDefaults.standard.object(forKey: "duckBoostDB") as? Float) ?? 10
    var callActive = false
    var callOnCount = 0
    var ftObjs: [AudioObjectID] = []
    var callTimer: Timer?
    var othersAttempts = 0                   // the "everything else" tap is retried a few times if it never starts
    var othersFailed = false
    var pendingOthers: Set<AudioObjectID>?   // a changed process set must be seen twice before we rebuild

    func boostLinear() -> Float { callActive ? powf(10, duckBoostDB / 20) : 1 }

    func applyBoost() {
        let b = boostLinear()
        for (k, t) in taps where !isCallKey(k) { t.boost.pointee = b }
    }

    func refreshFaceTimeProcs() {
        ftObjs = audioProcesses().filter { isFaceTimeProcess($0.bundleID) }.map { $0.obj }
    }

    // Everything that isn't FaceTime, DuckFree itself, or already tapped on its own.
    // Only audio that belongs to a regular app the user runs (plus browser/WebKit helpers).
    // System daemons are never captured: some of them carry parts of the call's own audio, and
    // capturing those would replay the call itself from DuckFree, where macOS ducks it.
    func isUserApp(_ p: AudioProc) -> Bool {
        if p.bundleID.hasPrefix("com.apple.WebKit") { return true }
        guard let app = owningApp(p.pid) else { return false }
        return !(app.bundleIdentifier ?? "").lowercased().hasPrefix("com.apple.facetime")
    }

    func othersProcs() -> [AudioObjectID] {
        let tappedElsewhere = Set(taps.filter { $0.key != othersKey }.values.flatMap { $0.procs })
        return audioProcesses()
            .filter { !isFaceTimeProcess($0.bundleID) && !$0.bundleID.lowercased().contains("unduck")
                      && !tappedElsewhere.contains($0.obj) && isUserApp($0) }
            .map { $0.obj }
    }

    func ensureOthers() {
        guard callActive, duckBoostDB > 0, !othersFailed, UserDefaults.standard.bool(forKey: "everythingElse"),
              taps[othersKey] == nil else { return }
        let procs = othersProcs()
        guard !procs.isEmpty, let uid = stringProp(defaultOutputID(), kAudioDevicePropertyDeviceUID) else { return }
        var err = ""
        if let t = AppTap(procs: procs, outputUID: uid, gain: gains[othersKey] ?? 1.0, boost: 1, error: &err) {
            taps[othersKey] = t
            dlog("others tap created: \(procs.count) processes")
        } else {
            dlog("others tap failed: \(err)")
        }
    }

    // A tap whose audio callback never ran is dead weight: drop it (and retry the "everything else" tap).
    func removeStalledTaps() {
        for (k, t) in taps where Date().timeIntervalSince(t.createdAt) > 3 && t.stats[0] == 0 {
            dlog("tap \(k) never started; removing")
            t.teardown(); taps[k] = nil
            if k == othersKey {
                othersAttempts += 1
                if othersAttempts >= 1 { othersFailed = true; dlog("giving up on the everything-else tap for this call") }
            } else {
                gains[k] = nil
            }
        }
    }

    func removeOthers() {
        taps[othersKey]?.teardown()
        taps[othersKey] = nil
    }

    func setCall(_ active: Bool) {
        guard active != callActive else { return }
        callActive = active
        dlog("call \(active ? "started" : "ended"): boost=\(duckBoostDB) dB")
        if active {
            othersAttempts = 0; othersFailed = false
            applyBoost()          // the one-second tick creates the "everything else" tap
        } else {
            // Drop the boost first, then hand the audio straight back to the apps.
            for (k, t) in taps where !isCallKey(k) { t.boost.pointee = 1 }
            removeOthers()
        }
    }

    // Runs 10x a second so the boost is released almost as soon as the call's microphone stops.
    func callTick() {
        guard duckBoostDB > 0 else { if callActive { setCall(false) }; callOnCount = 0; return }
        let on = ftObjs.contains(where: isRunningInput)
        callOnCount = on ? callOnCount + 1 : 0
        if !callActive, duckBoostDB > 0, callOnCount >= 3 { setCall(true) }
        else if callActive, !on || duckBoostDB <= 0 { setCall(false) }
    }

    @objc func setDuckBoost(_ s: NSMenuItem) {
        duckBoostDB = Float(s.tag)
        UserDefaults.standard.set(duckBoostDB, forKey: "duckBoostDB")
        if callActive {
            if duckBoostDB > 0 { ensureOthers(); applyBoost() } else { setCall(false) }
        }
    }
    func isCallKey(_ key: String) -> Bool { key == "facetime" }

    var lastRoute: String?

    // Keep taps in step with macOS: rebuild them when the output device or its sample rate
    // changes, or when an app's set of audio processes changes (FaceTime restarts its audio
    // when a screen share starts or ends).
    func maintainTaps() {
        guard !taps.isEmpty else { lastRoute = nil; return }
        let sig = routeSignature()
        let routeChanged = lastRoute != nil && lastRoute != sig
        lastRoute = sig
        let procs = audioProcesses().filter { !$0.bundleID.lowercased().contains("unduck") }
        let all = Dictionary(uniqueKeysWithValues: group(procs).map { ($0.key, $0) })
        for (k, t) in taps {
            if k == othersKey {
                let p = Set(othersProcs())
                if p.isEmpty { continue }
                if routeChanged || (p != Set(t.procs) && pendingOthers == p) {
                    pendingOthers = nil
                    dlog("others changed: rebuilding (routeChanged=\(routeChanged))")
                    retap(k, procs: Array(p))
                } else {
                    pendingOthers = (p != Set(t.procs)) ? p : nil
                }
                continue
            }
            guard let g = all[k] else { continue }
            if routeChanged || Set(g.procs) != Set(t.procs) { retap(k, procs: g.procs) }
        }
    }

    func retap(_ key: String, procs: [AudioObjectID]) {
        guard let old = taps[key] else { return }
        let g = old.gain.pointee, b = old.boost.pointee
        old.teardown(); taps[key] = nil
        guard let uid = stringProp(defaultOutputID(), kAudioDevicePropertyDeviceUID) else { gains[key] = nil; return }
        var err = ""
        if let t = AppTap(procs: procs, outputUID: uid, gain: g, boost: b, error: &err) {
            taps[key] = t; dlog("retapped \(key)")
        } else {
            gains[key] = nil; dlog("retap failed \(key): \(err)")
        }
    }

    @objc func toggleFaceTime() {
        showFaceTime.toggle()
        UserDefaults.standard.set(showFaceTime, forKey: "showFaceTime")
        if !showFaceTime {
            for k in Array(taps.keys) where isCallKey(k) { taps[k]?.teardown(); taps[k] = nil; gains[k] = nil }
        }
    }

    func signature(_ groups: [AppGroup]) -> [String] {
        groups.map { "\($0.key):\($0.procs.sorted())" }
    }

    // Remove taps whose app has quit, so its audio path and slider setting don't linger.
    func cleanupDeadTaps() {
        guard !taps.isEmpty else { return }
        let alive = Set(audioProcesses().map { $0.obj })
        for (k, t) in taps where !t.procs.contains(where: { alive.contains($0) }) {
            dlog("app gone, removing tap \(k)")
            t.teardown(); taps[k] = nil; gains[k] = nil
        }
    }

    func tick() {
        cleanupDeadTaps()
        removeStalledTaps()
        if callActive { ensureOthers(); applyBoost() }
        if duckBoostDB > 0 { refreshFaceTimeProcs() }
        if !sliderDragging { maintainTaps() }
        guard menuOpen, !sliderDragging, let menu = item.menu else { return }
        let groups = visibleGroups()
        if signature(groups) != shownSignature { rebuild(menu, groups) }
    }

    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) { menuOpen = false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        cleanupDeadTaps()
        rebuild(menu, visibleGroups())
    }

    func rebuild(_ menu: NSMenu, _ groups: [AppGroup]) {
        menu.removeAllItems()
        shownSignature = signature(groups)

        let title = NSMenuItem(title: groups.isEmpty ? "No app is playing audio" : "Per-app volume", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)

        for g in groups {
            let mi = NSMenuItem()
            mi.view = makeRow(for: g)
            menu.addItem(mi)
        }

        menu.addItem(.separator())
        let reset = NSMenuItem(title: "Reset all to 100%", action: #selector(resetAction), keyEquivalent: "")
        reset.target = self; menu.addItem(reset)
        #if DIAGNOSTICS
        let diag = NSMenuItem(title: "Diagnostics (copies to clipboard)…", action: #selector(showDiagnostics), keyEquivalent: "")
        diag.target = self; menu.addItem(diag)
        #endif
        menu.addItem(.separator())
        let ft = NSMenuItem(title: "Allow adjusting FaceTime's own volume", action: #selector(toggleFaceTime), keyEquivalent: "")
        ft.target = self; ft.state = showFaceTime ? .on : .off
        menu.addItem(ft)
        let comp = NSMenuItem(title: "FaceTime duck compensation", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for db in [0, 5, 10, 15, 20] {
            let mi = NSMenuItem(title: db == 0 ? "Off" : "+\(db) dB", action: #selector(setDuckBoost(_:)), keyEquivalent: "")
            mi.target = self; mi.tag = db; mi.state = Int(duckBoostDB) == db ? .on : .off
            sub.addItem(mi)
        }
        comp.submenu = sub
        menu.addItem(comp)
        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.target = self; login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        let about = NSMenuItem(title: "About DuckFree", action: #selector(showAbout), keyEquivalent: "")
        about.target = self; menu.addItem(about)
        menu.addItem(NSMenuItem(title: "Quit DuckFree", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    var names: [String: String] = [:]
    func displayName(for key: String) -> String { names[key] ?? key }

    func makeRow(for g: AppGroup) -> NSView {
        names[g.key] = g.name
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 44))
        let label = NSTextField(labelWithString: g.name)
        label.frame = NSRect(x: 14, y: 24, width: 170, height: 16)
        label.font = .menuFont(ofSize: 13)
        let pct = NSTextField(labelWithString: "")
        pct.frame = NSRect(x: 190, y: 24, width: 56, height: 16)
        pct.alignment = .right
        pct.font = .menuFont(ofSize: 12)
        pct.textColor = .secondaryLabelColor

        let slider = GainSlider(value: Double(gains[g.key] ?? 1.0), minValue: 0, maxValue: 2,
                                target: self, action: #selector(sliderChanged(_:)))
        slider.frame = NSRect(x: 14, y: 4, width: 232, height: 18)
        slider.key = g.key; slider.valueLabel = pct; slider.appGroup = g
        pct.stringValue = "\(Int(((gains[g.key] ?? 1.0) * 100).rounded()))%"

        row.addSubview(label); row.addSubview(pct); row.addSubview(slider)
        return row
    }

    @objc func sliderChanged(_ s: GainSlider) {
        var v = Float(s.doubleValue)
        if abs(v - 1.0) < 0.03 { v = 1.0; s.doubleValue = 1.0 }   // snap to 100%
        s.valueLabel?.stringValue = "\(Int((v * 100).rounded()))%"
        gains[s.key] = v
        dlog("slider \(s.key) -> \(v)")
        guard let g = s.appGroup else { dlog("slider has no group"); return }
        apply(group: g, gain: v)
    }

    func apply(group g: AppGroup, gain: Float) {
        if g.key == othersKey { taps[othersKey]?.gain.pointee = gain; return }
        if let tap = taps[g.key] {
            if Set(tap.procs) == Set(g.procs) { tap.gain.pointee = gain; return }
            tap.teardown(); taps[g.key] = nil          // process list changed: rebuild
        }
        if gain == 1.0 { return }                      // nothing to do until it differs from 100%
        guard let uid = stringProp(defaultOutputID(), kAudioDevicePropertyDeviceUID) else { return }
        var err = ""
        if let tap = AppTap(procs: g.procs, outputUID: uid, gain: gain, boost: boostLinear(), error: &err) {
            taps[g.key] = tap
            if callActive { maintainTaps() }   // take this app out of the "everything else" tap
        } else {
            gains[g.key] = 1.0
            alert(err)
        }
    }

    #if DIAGNOSTICS
    @objc func showDiagnostics() {
        var t = "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        let out = defaultOutputID()
        t += "Default output: \(stringProp(out, kAudioObjectPropertyName) ?? "?") [\(stringProp(out, kAudioDevicePropertyDeviceUID) ?? "?")]\n\n"
        t += "Processes with audio:\n"
        for p in audioProcesses() {
            t += "  pid \(p.pid) \(p.bundleID) running=\(isRunningOutput(p))\n"
        }
        t += "\nGroups:\n"
        for g in group(audioProcesses().filter(isRunningOutput)) { t += "  \(g.name) key=\(g.key) procs=\(g.procs)\n" }
        t += "\nCall active: \(callActive), boost \(duckBoostDB) dB, FaceTime procs \(ftObjs), mic in use: \(ftObjs.map { isRunningInput($0) })\nGains: \(gains)\n\nActive taps:\n"
        for (k, tap) in taps { t += "  \(k) gain=\(tap.gain.pointee) \(tap.statsText)\n" }
        let names = Dictionary(uniqueKeysWithValues: audioProcesses().map { ($0.obj, $0.bundleID) })
        t += "\nTapped processes:\n"
        for (k, tap) in taps { t += "  \(k): " + tap.procs.map { names[$0] ?? "?" }.sorted().joined(separator: ", ") + "\n" }
        t += "\nLog:\n" + logLines.suffix(25).joined(separator: "\n")
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string)
        let a = NSAlert(); a.messageText = "DuckFree diagnostics (copied to clipboard)"
        a.informativeText = String(t.prefix(1500)); a.runModal()
    }

    #endif

    @objc func toggleLaunchAtLogin() {
        let svc = SMAppService.mainApp
        do {
            if svc.status == .enabled { try svc.unregister() } else { try svc.register() }
        } catch {
            alert("Could not change the login item: \(error.localizedDescription)\n\nMove DuckFree to your Applications folder and try again.")
            return
        }
        if svc.status == .requiresApproval {
            alert("macOS needs your approval. Open System Settings > General > Login Items and allow DuckFree.")
        }
    }

    @objc func showAbout() {
        let a = NSAlert()
        a.messageText = "DuckFree 1.5"
        a.informativeText = "A per-app volume mixer for the menu bar. It lets you turn other apps back up while FaceTime is ducking them.\n\nCreated by sudoresolve\nMIT License"
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "github.com/sudoresolve")
        if a.runModal() == .alertSecondButtonReturn {
            NSWorkspace.shared.open(URL(string: "https://github.com/sudoresolve")!)
        }
    }

    func alert(_ text: String) {
        let a = NSAlert(); a.messageText = "DuckFree"; a.informativeText = text; a.runModal()
    }

    @objc func resetAction() { resetAll(); if callActive { ensureOthers(); applyBoost() } }
    func resetAll() {
        for (k, t) in taps { dlog("reset \(k): gain=\(t.gain.pointee) \(t.statsText)") }
        for (_, t) in taps { t.teardown() }
        taps.removeAll(); gains.removeAll()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
