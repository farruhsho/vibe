import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../domain/entities/track.dart';
import 'spotify_service.dart';

/// Сервис для управления воспроизведением через Spotify Web API
/// Работает с активным устройством пользователя (телефон, компьютер, колонка)
class SpotifyPlaybackService {
  static const String _baseUrl = 'https://api.spotify.com/v1/me/player';

  /// Получить список доступных устройств
  static Future<List<SpotifyDevice>> getDevices() async {
    try {
      final token = await SpotifyService.getUserToken();
      if (token == null) {
        debugPrint('❌ No user token for Spotify playback');
        return [];
      }

      final response = await http.get(
        Uri.parse('$_baseUrl/devices'),
        headers: {'Authorization': 'Bearer $token'},
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final devices = (data['devices'] as List)
            .map((d) => SpotifyDevice.fromJson(d))
            .toList();
        debugPrint('✅ Found ${devices.length} Spotify devices');
        return devices;
      }
      
      debugPrint('❌ Failed to get devices: ${response.statusCode}');
      return [];
    } catch (e) {
      debugPrint('❌ Error getting devices: $e');
      return [];
    }
  }

  /// Воспроизвести трек на активном устройстве
  /// Возвращает true если успешно началось воспроизведение
  static Future<bool> playTrack(Track track, {String? deviceId}) async {
    try {
      final token = await SpotifyService.getUserToken();
      if (token == null) {
        debugPrint('❌ No user token - need to connect Spotify');
        return false;
      }

      // Формируем Spotify URI для трека
      final spotifyUri = track.spotifyUri.isNotEmpty 
          ? track.spotifyUri 
          : 'spotify:track:${track.id}';

      debugPrint('🎵 Playing via Spotify API: $spotifyUri');

      final uri = deviceId != null
          ? Uri.parse('$_baseUrl/play?device_id=$deviceId')
          : Uri.parse('$_baseUrl/play');

      final response = await http.put(
        uri,
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'uris': [spotifyUri],
        }),
      );

      if (response.statusCode == 204 || response.statusCode == 200) {
        debugPrint('✅ Spotify playback started: ${track.name}');
        return true;
      } else if (response.statusCode == 404) {
        debugPrint('❌ No active Spotify device found');
        // Попробуем найти и активировать устройство
        final devices = await getDevices();
        if (devices.isNotEmpty) {
          final activeDevice = devices.firstWhere(
            (d) => d.isActive,
            orElse: () => devices.first,
          );
          debugPrint('🔄 Trying device: ${activeDevice.name}');
          return await playTrack(track, deviceId: activeDevice.id);
        }
        return false;
      } else if (response.statusCode == 403) {
        debugPrint('❌ Spotify Premium required for playback');
        return false;
      }

      debugPrint('❌ Spotify playback failed: ${response.statusCode} ${response.body}');
      return false;
    } catch (e) {
      debugPrint('❌ Error playing track: $e');
      return false;
    }
  }

  /// Воспроизвести очередь треков
  static Future<bool> playQueue(List<Track> tracks, {int startIndex = 0}) async {
    if (tracks.isEmpty) return false;

    try {
      final token = await SpotifyService.getUserToken();
      if (token == null) return false;

      final uris = tracks.map((t) => 
        t.spotifyUri.isNotEmpty ? t.spotifyUri : 'spotify:track:${t.id}'
      ).toList();

      final response = await http.put(
        Uri.parse('$_baseUrl/play'),
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({
          'uris': uris,
          'offset': {'position': startIndex},
        }),
      );

      if (response.statusCode == 204 || response.statusCode == 200) {
        debugPrint('✅ Spotify queue started with ${tracks.length} tracks');
        return true;
      }

      debugPrint('❌ Spotify queue failed: ${response.statusCode}');
      return false;
    } catch (e) {
      debugPrint('❌ Error playing queue: $e');
      return false;
    }
  }

  /// Пауза
  static Future<bool> pause() async {
    try {
      final token = await SpotifyService.getUserToken();
      if (token == null) return false;

      final response = await http.put(
        Uri.parse('$_baseUrl/pause'),
        headers: {'Authorization': 'Bearer $token'},
      );

      return response.statusCode == 204;
    } catch (e) {
      debugPrint('❌ Error pausing: $e');
      return false;
    }
  }

  /// Продолжить воспроизведение
  static Future<bool> resume() async {
    try {
      final token = await SpotifyService.getUserToken();
      if (token == null) return false;

      final response = await http.put(
        Uri.parse('$_baseUrl/play'),
        headers: {'Authorization': 'Bearer $token'},
      );

      return response.statusCode == 204 || response.statusCode == 200;
    } catch (e) {
      debugPrint('❌ Error resuming: $e');
      return false;
    }
  }

  /// Следующий трек
  static Future<bool> skipNext() async {
    try {
      final token = await SpotifyService.getUserToken();
      if (token == null) return false;

      final response = await http.post(
        Uri.parse('$_baseUrl/next'),
        headers: {'Authorization': 'Bearer $token'},
      );

      return response.statusCode == 204;
    } catch (e) {
      debugPrint('❌ Error skipping: $e');
      return false;
    }
  }

  /// Предыдущий трек
  static Future<bool> skipPrevious() async {
    try {
      final token = await SpotifyService.getUserToken();
      if (token == null) return false;

      final response = await http.post(
        Uri.parse('$_baseUrl/previous'),
        headers: {'Authorization': 'Bearer $token'},
      );

      return response.statusCode == 204;
    } catch (e) {
      debugPrint('❌ Error going previous: $e');
      return false;
    }
  }

  /// Получить текущее состояние воспроизведения
  static Future<SpotifyPlayerState?> getPlayerState() async {
    try {
      final token = await SpotifyService.getUserToken();
      if (token == null) return null;

      final response = await http.get(
        Uri.parse(_baseUrl),
        headers: {'Authorization': 'Bearer $token'},
      );

      if (response.statusCode == 200) {
        return SpotifyPlayerState.fromJson(jsonDecode(response.body));
      }

      return null;
    } catch (e) {
      debugPrint('❌ Error getting player state: $e');
      return null;
    }
  }

  /// Перемотка к позиции (в миллисекундах)
  static Future<bool> seek(int positionMs) async {
    try {
      final token = await SpotifyService.getUserToken();
      if (token == null) return false;

      final response = await http.put(
        Uri.parse('$_baseUrl/seek?position_ms=$positionMs'),
        headers: {'Authorization': 'Bearer $token'},
      );

      return response.statusCode == 204;
    } catch (e) {
      debugPrint('❌ Error seeking: $e');
      return false;
    }
  }

  /// Проверить доступность Spotify для воспроизведения
  static Future<bool> isAvailable() async {
    final token = await SpotifyService.getUserToken();
    if (token == null) return false;

    final devices = await getDevices();
    return devices.isNotEmpty;
  }
}

/// Устройство Spotify
class SpotifyDevice {
  final String id;
  final String name;
  final String type;
  final bool isActive;
  final int volumePercent;

  SpotifyDevice({
    required this.id,
    required this.name,
    required this.type,
    required this.isActive,
    required this.volumePercent,
  });

  factory SpotifyDevice.fromJson(Map<String, dynamic> json) {
    return SpotifyDevice(
      id: json['id'] ?? '',
      name: json['name'] ?? 'Unknown Device',
      type: json['type'] ?? 'Unknown',
      isActive: json['is_active'] ?? false,
      volumePercent: json['volume_percent'] ?? 100,
    );
  }
}

/// Состояние плеера Spotify
class SpotifyPlayerState {
  final bool isPlaying;
  final int progressMs;
  final int durationMs;
  final String? trackId;
  final String? trackName;
  final String? artistName;
  final SpotifyDevice? device;

  SpotifyPlayerState({
    required this.isPlaying,
    required this.progressMs,
    required this.durationMs,
    this.trackId,
    this.trackName,
    this.artistName,
    this.device,
  });

  factory SpotifyPlayerState.fromJson(Map<String, dynamic> json) {
    final item = json['item'] as Map<String, dynamic>?;
    final device = json['device'] as Map<String, dynamic>?;
    
    return SpotifyPlayerState(
      isPlaying: json['is_playing'] ?? false,
      progressMs: json['progress_ms'] ?? 0,
      durationMs: item?['duration_ms'] ?? 0,
      trackId: item?['id'],
      trackName: item?['name'],
      artistName: (item?['artists'] as List?)?.isNotEmpty == true
          ? item!['artists'][0]['name']
          : null,
      device: device != null ? SpotifyDevice.fromJson(device) : null,
    );
  }
}
