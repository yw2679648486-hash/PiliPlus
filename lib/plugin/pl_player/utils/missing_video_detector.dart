/// Tells when only the sound of a video is played though it has a picture.
///
/// mpv does that when the output or the decoder of the video doesn't start, or
/// when a live stream only announces its picture after the sound. It doesn't
/// try again by itself.
class MissingVideoDetector {
  /// A picture may take a moment longer than the sound.
  static const _patience = 2;
  static const _maxAttempts = 3;

  int _seconds = 0;
  int _attempts = 0;

  /// How often the video track had to be selected again.
  int restarts = 0;

  /// To be called for every second played. Returns whether the video track has
  /// to be selected again.
  bool onSecond({required bool isExpected, required bool Function() isOff}) {
    if (!isExpected || _attempts >= _maxAttempts || !isOff()) {
      _seconds = 0;
      return false;
    }
    if (++_seconds < _patience) return false;
    _seconds = 0;
    _attempts++;
    restarts++;
    return true;
  }

  /// To start over with another video.
  void reset() {
    _seconds = _attempts = restarts = 0;
  }
}
