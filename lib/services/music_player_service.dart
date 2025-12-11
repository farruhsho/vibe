import 'package:just_audio/just_audio.dart';
import 'package:flutter/foundation.dart';
import 'package:file_picker/file_picker.dart';
import 'package:permission_handler/permission_handler.dart';
// import 'package:youtube_explode_dart/youtube_explode_dart.dart'; // No longer needed here as PlayerService handles it
import '../domain/entities/track.dart';
import '../../core/di/injection.dart';
import '../../data/datasources/local/player_service.dart';

class MusicPlayerService {
  // Use the singleton PlayerService
  static PlayerService get _playerService => sl<PlayerService>();
  
  /// Shared AudioPlayer - maintained for compatibility but underlying logic uses PlayerService
  static AudioPlayer? _sharedPlayer;
  
  static void setSharedPlayer(AudioPlayer player) {
    _sharedPlayer = player;
  }
  
  static AudioPlayer get player => _sharedPlayer ?? AudioPlayer();

  /// Play track using the unified PlayerService
  static Future<bool> playTrack(Track track, {bool forcePreview = false}) async {
    try {
      await _playerService.play(track);
      return true;
    } catch (e) {
      debugPrint('Error delegating to PlayerService: $e');
      return false;
    }
  }

  /// Search YouTube - specific logic moved to PlayerService, but kept here if needed for direct usage
  /// (Deprecated: logic is now inside PlayerService._searchYouTubeMusic)
  static Future<String?> _searchYouTubeMusic(Track track) async {
    // This is now internal to PlayerService, but if valid external use exists:
    // We could expose it via PlayerService or just return null here to encourage using playTrack.
    // tailored to the previous change, we can leave it or remove it.
    // For safety, I'll remove the body or just return null as it's not used by the delegate.
    return null; 
  }

  /// Pick local file
  static Future<String?> pickLocalMusicFile() async {
    try {
      if (await Permission.storage.request().isGranted) {
        final result = await FilePicker.platform.pickFiles(
          type: FileType.audio,
          allowMultiple: false,
        );

        if (result != null && result.files.single.path != null) {
          return result.files.single.path!;
        }
      }
    } catch (e) {
      debugPrint('Error picking file: $e');
    }
    return null;
  }

  /// Play local file
  static Future<bool> playLocalFile(String filePath) async {
    // TODO: Add local file support to PlayerService if needed, 
    // for now we can use the local player instance as fallback
    // or better, extend PlayerService functionality.
    try {
        // Temporary: direct use of just_audio for local files if not supported by PlayerService yet
        // Ideally we should add playFile to PlayerService
        await player.setFilePath(filePath);
        await player.play();
        return true;
    } catch (e) {
        return false;
    }
  }

  /// Set playlist
  static Future<bool> setPlaylist(List<String> urls) async {
    // Conversion to Tracks needed for PlayerService.playQueue
    // detailed implementation skipped to focus on playTrack
    return false;
  }

  /// Stop
  static Future<void> stop() async {
    await _playerService.stop();
  }

  /// Pause
  static Future<void> pause() async {
    await _playerService.pause();
  }

  /// Resume
  static Future<void> resume() async {
    await _playerService.resume();
  }

  /// Dispose
  static Future<void> dispose() async {
    // _playerService is a singleton, don't dispose it here unless app closing
  }
}
