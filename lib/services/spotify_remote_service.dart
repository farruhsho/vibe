import 'package:flutter/foundation.dart';
import '../domain/entities/track.dart';

/// Сервис для работы с Spotify - сейчас заглушка
/// Вся музыка воспроизводится через PlayerService (YouTube)
class SpotifyRemoteService {
  static bool _isConnected = false;

  /// Проверка подключения (не используется)
  static bool get isConnected => _isConnected;

  /// "Подключение" - заглушка
  static Future<bool> connect() async {
    _isConnected = true;
    return true;
  }

  /// Отключение
  static Future<void> disconnect() async {
    _isConnected = false;
  }

  /// Воспроизвести трек - не используется (все треки идут через PlayerService -> YouTube)
  static Future<bool> playTrack(Track track) async {
    debugPrint('⚠️ SpotifyRemoteService.playTrack not used - use PlayerService.play() instead');
    return false;
  }

  /// Методы управления - не поддерживаются
  static Future<void> pause() async {
    debugPrint('⚠️ Pause not supported');
  }

  static Future<void> resume() async {
    debugPrint('⚠️ Resume not supported');
  }

  static Future<void> skipNext() async {
    debugPrint('⚠️ Skip next not supported');
  }

  static Future<void> skipPrevious() async {
    debugPrint('⚠️ Skip previous not supported');
  }

  static Future<bool> queueTrack(Track track) async {
    debugPrint('⚠️ Queue not supported');
    return false;
  }

  static Future<dynamic> getPlayerState() async {
    return null;
  }

  static Stream<dynamic> subscribeToPlayerState() {
    return Stream.empty();
  }
}
