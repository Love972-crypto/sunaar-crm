import 'package:just_audio/just_audio.dart';

/// Coarse playback state the Calls player UI cares about.
enum CallPlayerState { idle, loading, playing, paused, completed }

/// The minimal audio surface the Calls tab depends on. Abstracted so widget tests inject a
/// fake — the real just_audio plugin throws `MissingPluginException` off-device, and its
/// streams never complete (so `pumpAndSettle` would hang; tests use timed `pump()`).
/// [JustAudioCallPlayer] is the production implementation.
abstract class CallAudioHandle {
  Stream<Duration> get positionStream;
  Stream<Duration?> get durationStream;
  Stream<CallPlayerState> get stateStream;

  /// Load a (presigned) URL. Throws on a network / decode / expired-URL error so the caller
  /// can surface a re-tap-to-reload affordance instead of a frozen control.
  Future<void> setUrl(String url);

  /// Load a LOCAL device file path (the agent's own un-uploaded OEM recording on the Call-logs
  /// page). Throws if the file is missing/undecodable so the caller can show an error.
  Future<void> setFilePath(String path);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> stop();
  Future<void> dispose();
}

/// Production [CallAudioHandle] backed by just_audio (ExoPlayer on Android, AVFoundation on
/// iOS, HTML5 <audio> on web). One instance is shared by the Calls tab → at most one
/// recording ever plays at a time.
class JustAudioCallPlayer implements CallAudioHandle {
  JustAudioCallPlayer() : _player = AudioPlayer();

  final AudioPlayer _player;

  @override
  Stream<Duration> get positionStream => _player.positionStream;

  @override
  Stream<Duration?> get durationStream => _player.durationStream;

  @override
  Stream<CallPlayerState> get stateStream => _player.playerStateStream.map((s) {
        switch (s.processingState) {
          case ProcessingState.idle:
            return CallPlayerState.idle;
          case ProcessingState.loading:
          case ProcessingState.buffering:
            return CallPlayerState.loading;
          case ProcessingState.ready:
            return s.playing ? CallPlayerState.playing : CallPlayerState.paused;
          case ProcessingState.completed:
            return CallPlayerState.completed;
        }
      });

  @override
  Future<void> setUrl(String url) => _player.setUrl(url);

  @override
  Future<void> setFilePath(String path) => _player.setFilePath(path);

  // play() resolves only when playback ENDS in just_audio — the caller fires it without
  // awaiting and drives the UI off stateStream instead.
  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> dispose() => _player.dispose();
}
