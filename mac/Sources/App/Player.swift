import AVFoundation
import EarshotCore

/// Plays a transcript's audio; both sides of a call together.
@MainActor final class Player: ObservableObject {
  @Published private(set) var playing: UUID?
  var onTime: (Double?) -> Void = { _ in }
  private var tracks = [AVAudioPlayer](), loaded: UUID?, files: RecordingFiles?, id: UUID?, timer: Timer?

  func open(_ s: Session?) {
    guard s?.id != id || s?.files != files else { return }
    pause(); tracks = []; loaded = nil; onTime(nil); id = s?.id; files = s?.files
  }
  func toggle() { playing == nil ? play(from: nil) : pause() }
  func play(from t: Double?) {
    guard let files, let id else { return }
    if loaded != id { tracks = [files.me, files.others].compactMap { $0 }.compactMap { try? AVAudioPlayer(contentsOf: $0) }; loaded = id }
    guard let first = tracks.first else { return }
    let at = t ?? (first.currentTime >= first.duration - 0.1 ? 0 : first.currentTime), start = first.deviceCurrentTime + 0.05
    for p in tracks { p.stop(); p.prepareToPlay(); p.currentTime = min(at, p.duration); p.play(atTime: start) }
    playing = id
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
  }
  func pause() { for p in tracks { p.pause() }; timer?.invalidate(); timer = nil; if playing != nil { playing = nil } }
  private func tick() {
    guard let longest = tracks.max(by: { $0.duration < $1.duration }) else { return }
    if tracks.contains(where: \.isPlaying) || longest.currentTime > 0 && longest.currentTime < 0.2 { onTime(longest.currentTime) } else { pause(); onTime(nil) }
  }
}
