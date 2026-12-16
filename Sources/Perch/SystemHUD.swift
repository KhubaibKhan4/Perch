import AppKit
import CoreAudio
import AudioToolbox
import SwiftUI

/// Shows volume and screen-brightness changes in the island.
/// Volume comes from Core Audio; brightness is read from the display (built-in screens).
final class SystemHUD {
    static let shared = SystemHUD()

    private var device = AudioObjectID(kAudioObjectUnknown)
    private var lastVolume: Float?
    private var lastMuted: Bool?
    private var lastBrightness: Float?
    private var brightnessTimer: Timer?
    private let listenerQueue = DispatchQueue.main
    private var started = false

    var enabled: Bool { UserDefaults.standard.bool(forKey: Prefs.systemHUD) }

    func start() {
        guard !started else { return }
        started = true
        watchDefaultDevice()
        attachVolumeListeners()
        lastBrightness = Self.brightness()
        // Brightness has no change notification; a light poll with slack lets macOS batch the wakeups.
        let t = Timer(timeInterval: 0.35, repeats: true) { [weak self] _ in self?.pollBrightness() }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        brightnessTimer = t
    }

    // MARK: Volume

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private func watchDefaultDevice() {
        device = Self.defaultOutputDevice()
        var addr = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, listenerQueue) { [weak self] _, _ in
            guard let self else { return }
            self.device = Self.defaultOutputDevice()
            self.lastVolume = Self.volume(of: self.device)
            self.lastMuted = Self.muted(self.device)
            self.attachVolumeListeners()
        }
    }

    private func attachVolumeListeners() {
        lastVolume = Self.volume(of: device)
        lastMuted = Self.muted(device)
        let dev = device
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute] {
            var addr = Self.address(selector, kAudioDevicePropertyScopeOutput)
            guard AudioObjectHasProperty(dev, &addr) else { continue }
            AudioObjectAddPropertyListenerBlock(dev, &addr, listenerQueue) { [weak self] _, _ in
                guard let self, dev == self.device else { return }
                self.volumeChanged()
            }
        }
    }

    private func volumeChanged() {
        guard let volume = Self.volume(of: device) else { return }
        let muted = Self.muted(device)
        defer { lastVolume = volume; lastMuted = muted }
        guard enabled, volume != lastVolume || muted != lastMuted else { return }
        ActivityCenter.shared.show(IslandAlert(kind: .volume(Double(volume), muted)), for: 1.6)
    }

    static func defaultOutputDevice() -> AudioObjectID {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    static func volume(of device: AudioObjectID) -> Float? {
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &addr),
              AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func muted(_ device: AudioObjectID) -> Bool {
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(device, &addr),
              AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr else { return false }
        return value != 0
    }

    // MARK: Brightness

    private typealias GetBrightness = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private static let getBrightness: GetBrightness? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let sym = dlsym(handle, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(sym, to: GetBrightness.self)
    }()

    /// Brightness of the built-in display (0…1), or nil on Macs without one.
    static func brightness() -> Float? {
        guard let get = getBrightness else { return nil }
        let builtIn = NSScreen.screens.compactMap { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 }
            .first { CGDisplayIsBuiltin($0) != 0 }
        guard let display = builtIn else { return nil }
        var value: Float = 0
        return get(display, &value) == 0 ? value : nil
    }

    private func pollBrightness() {
        guard enabled, let value = Self.brightness() else { return }
        defer { lastBrightness = value }
        guard let last = lastBrightness, abs(value - last) > 0.004 else { return }
        // Ignore the slow drift of auto-brightness: only show quick jumps, like a key press.
        guard abs(value - last) > 0.02 || ActivityCenter.shared.isShowingBrightness else { return }
        ActivityCenter.shared.show(IslandAlert(kind: .brightness(Double(value))), for: 1.6)
    }
}

// MARK: - Views

/// Left of the notch: the icon. Right: a level bar.
struct LevelIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 22)
    }
}

struct LevelBar: View {
    let value: Double
    var tint: Color = .white
    var body: some View {
        HStack(spacing: 7) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.18))
                    Capsule().fill(tint).frame(width: max(5, geo.size.width * min(max(value, 0), 1)))
                }
            }
            .frame(width: 62, height: 5)
            Text("\(Int((value * 100).rounded()))")
                .font(.system(size: 11, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Theme.secondary)
                .frame(width: 22, alignment: .trailing)
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.9), value: value)
    }
}

extension SystemHUD {
    static func volumeSymbol(_ v: Double, muted: Bool) -> String {
        if muted || v <= 0.001 { return "speaker.slash.fill" }
        return v < 0.34 ? "speaker.wave.1.fill" : v < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
    static func brightnessSymbol(_ v: Double) -> String { v < 0.5 ? "sun.min.fill" : "sun.max.fill" }
}
