import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';
import '../domain/entities/track.dart';

/// Сервис для воспроизведения музыки через приложение Spotify
class SpotifySdkService {
  static bool _spotifyAppAvailable = true;

  /// Воспроизвести трек в приложении Spotify
  static Future<bool> playTrack(Track track) async {
    try {
      // Spotify URI формат: spotify:track:ID
      final spotifyUri = Uri.parse(track.spotifyUri);
      
      // Пробуем открыть в Spotify app
      if (await canLaunchUrl(spotifyUri)) {
        await launchUrl(spotifyUri, mode: LaunchMode.externalApplication);
        debugPrint('▶️ Открыто в Spotify: ${track.name}');
        return true;
      }
      
      // Если URI не работает, пробуем https ссылку
      final trackId = track.id;
      final webUrl = Uri.parse('https://open.spotify.com/track/$trackId');
      
      if (await canLaunchUrl(webUrl)) {
        await launchUrl(webUrl, mode: LaunchMode.externalApplication);
        debugPrint('▶️ Открыто в Spotify Web: ${track.name}');
        return true;
      }
      
      _spotifyAppAvailable = false;
      debugPrint('❌ Spotify не установлен');
      return false;
    } catch (e) {
      debugPrint('❌ Ошибка открытия в Spotify: $e');
      return false;
    }
  }

  /// Воспроизвести трек по URI строке
  static Future<bool> playUri(String spotifyUri) async {
    try {
      final uri = Uri.parse(spotifyUri);
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('❌ Ошибка: $e');
      return false;
    }
  }

  /// Проверить доступность Spotify
  static bool get isSpotifyAvailable => _spotifyAppAvailable;
}
