import CoreAudio
import Foundation

/// Mutes the Mac's sound output while a dictation is recorded, and puts it back afterwards.
///
/// It mutes the output device in use (speakers, headphones) through Core Audio. A device that
/// cannot be muted is turned down to silence instead, and turned back up to where it was.
/// Sound the person had muted themselves is left alone, and so is a device whose sound they
/// changed while it was muted: `restore` only undoes what `mute` did.
@MainActor
public final class OutputMute {
  /// What `mute` changed, so `restore` can put exactly that back.
  private enum Change {
    case muted(AudioDeviceID, elements: [AudioObjectPropertyElement])
    case turnedDown(AudioDeviceID, volumes: [AudioObjectPropertyElement: Float32])
  }

  private var change: Change?

  public init() {}

  /// Whether the sound is muted by this object right now.
  public var isMuted: Bool { change != nil }

  /// Mutes the current output device. Does nothing when it is muted already.
  public func mute() {
    guard change == nil, let device = OutputMute.defaultOutput() else { return }
    // Some devices mute as a whole, others only channel by channel.
    for elements in [[kAudioObjectPropertyElementMain], [1, 2]] as [[AudioObjectPropertyElement]] {
      let settable = elements.filter { OutputMute.canSet(device, kAudioDevicePropertyMute, $0) }
      guard !settable.isEmpty else { continue }
      // Already silent: someone muted it on purpose, and it stays theirs to unmute.
      let loud = settable.filter { OutputMute.value(UInt32.self, device, kAudioDevicePropertyMute, $0) == 0 }
      guard !loud.isEmpty else { return }
      for element in loud { OutputMute.set(UInt32(1), device, kAudioDevicePropertyMute, element) }
      change = .muted(device, elements: loud)
      return
    }
    for elements in [[kAudioObjectPropertyElementMain], [1, 2]] as [[AudioObjectPropertyElement]] {
      var volumes: [AudioObjectPropertyElement: Float32] = [:]
      for element in elements where OutputMute.canSet(device, kAudioDevicePropertyVolumeScalar, element) {
        if let volume = OutputMute.value(Float32.self, device, kAudioDevicePropertyVolumeScalar, element),
          volume > 0
        {
          volumes[element] = volume
        }
      }
      guard !volumes.isEmpty else { continue }
      for element in volumes.keys {
        OutputMute.set(Float32(0), device, kAudioDevicePropertyVolumeScalar, element)
      }
      change = .turnedDown(device, volumes: volumes)
      return
    }
  }

  /// Puts back what `mute` changed. Does nothing when nothing was muted.
  public func restore() {
    guard let change else { return }
    self.change = nil
    switch change {
    case .muted(let device, let elements):
      for element in elements
      where OutputMute.value(UInt32.self, device, kAudioDevicePropertyMute, element) == 1 {
        OutputMute.set(UInt32(0), device, kAudioDevicePropertyMute, element)
      }
    case .turnedDown(let device, let volumes):
      for (element, volume) in volumes
      where OutputMute.value(Float32.self, device, kAudioDevicePropertyVolumeScalar, element) == 0 {
        OutputMute.set(volume, device, kAudioDevicePropertyVolumeScalar, element)
      }
    }
  }

  // MARK: Core Audio

  private static func address(
    _ selector: AudioObjectPropertySelector,
    _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
    scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput
  ) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
  }

  private static func defaultOutput() -> AudioDeviceID? {
    var place = address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
    var device = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    let status = AudioObjectGetPropertyData(
      AudioObjectID(kAudioObjectSystemObject),
      &place,
      0,
      nil,
      &size,
      &device
    )
    return status == noErr && device != kAudioObjectUnknown ? device : nil
  }

  private static func canSet(
    _ device: AudioDeviceID,
    _ selector: AudioObjectPropertySelector,
    _ element: AudioObjectPropertyElement
  ) -> Bool {
    var place = address(selector, element)
    guard AudioObjectHasProperty(device, &place) else { return false }
    var settable: DarwinBoolean = false
    return AudioObjectIsPropertySettable(device, &place, &settable) == noErr && settable.boolValue
  }

  // One version per type: Core Audio reads and writes raw bytes, so each value must be a plain
  // number of a known size.
  private static func value(
    _ type: UInt32.Type,
    _ device: AudioDeviceID,
    _ selector: AudioObjectPropertySelector,
    _ element: AudioObjectPropertyElement
  ) -> UInt32? {
    var place = address(selector, element)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(device, &place, 0, nil, &size, &value) == noErr ? value : nil
  }

  private static func value(
    _ type: Float32.Type,
    _ device: AudioDeviceID,
    _ selector: AudioObjectPropertySelector,
    _ element: AudioObjectPropertyElement
  ) -> Float32? {
    var place = address(selector, element)
    var value: Float32 = 0
    var size = UInt32(MemoryLayout<Float32>.size)
    return AudioObjectGetPropertyData(device, &place, 0, nil, &size, &value) == noErr ? value : nil
  }

  private static func set(
    _ value: UInt32,
    _ device: AudioDeviceID,
    _ selector: AudioObjectPropertySelector,
    _ element: AudioObjectPropertyElement
  ) {
    var place = address(selector, element)
    var value = value
    _ = AudioObjectSetPropertyData(device, &place, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
  }

  private static func set(
    _ value: Float32,
    _ device: AudioDeviceID,
    _ selector: AudioObjectPropertySelector,
    _ element: AudioObjectPropertyElement
  ) {
    var place = address(selector, element)
    var value = value
    _ = AudioObjectSetPropertyData(device, &place, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
  }
}
