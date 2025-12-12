import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import '../domain/entities/track.dart';
import '../data/models/track_model.dart';
import '../domain/entities/audio_features.dart';
import '../data/models/audio_features_model.dart';
import '../data/datasources/remote/spotify_auth_datasource.dart';
import 'recommendation_algorithm.dart';
import 'pattern_analyzer.dart';

class SpotifyService {
  // Spotify API credentials  
  static const String _clientId = '0c4284170a4f4c68a4834dc317e6bd11';
  static const String _clientSecret = 'ea6d94c8b0994d7295e49a7171ec5e14';

  // Кэш для client credentials токена
  static String? _cachedClientToken;
  static DateTime? _clientTokenExpiry;
  
  // Singleton instance of SpotifyAuthDatasource
  static final SpotifyAuthDatasource _spotifyAuth = SpotifyAuthDatasource();

  /// Получить user token (OAuth) если пользователь авторизован через Spotify
  /// Возвращает null если user не авторизован через Spotify OAuth
  static Future<String?> getUserToken() async {
    try {
      final token = await _spotifyAuth.getValidAccessToken();
      if (token != null) {
        debugPrint('✅ Используется Spotify User Token (OAuth)');
      }
      return token;
    } catch (e) {
      debugPrint('⚠️ User token недоступен: $e');
      return null;
    }
  }

  /// Получить лучший доступный токен:
  /// 1. User OAuth token (полный доступ к API)
  /// 2. Client Credentials token (ограниченный доступ)
  static Future<String> getBestAvailableToken() async {
    // Сначала пробуем user token
    final userToken = await getUserToken();
    if (userToken != null) {
      return userToken;
    }
    
    // Fallback на client credentials
    return getClientCredentialsToken();
  }

  /// Получить токен через Client Credentials Flow (без авторизации пользователя)
  static Future<String> getClientCredentialsToken() async {
    // Проверяем кэш
    if (_cachedClientToken != null && _clientTokenExpiry != null) {
      if (DateTime.now().isBefore(_clientTokenExpiry!)) {
        return _cachedClientToken!;
      }
    }

    try {
      final credentials = base64Encode(utf8.encode('$_clientId:$_clientSecret'));

      final response = await http.post(
        Uri.parse('https://accounts.spotify.com/api/token'),
        headers: {
          'Authorization': 'Basic $credentials',
          'Content-Type': 'application/x-www-form-urlencoded',
        },
        body: {'grant_type': 'client_credentials'},
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        _cachedClientToken = data['access_token'];
        final expiresIn = data['expires_in'] as int; // seconds
        _clientTokenExpiry = DateTime.now().add(Duration(seconds: expiresIn - 60)); // -60 для запаса

        debugPrint('✅ Spotify Client Token получен, действителен до: $_clientTokenExpiry');
        return _cachedClientToken!;
      } else {
        throw Exception('Failed to get token: ${response.statusCode}');
      }
    } catch (e) {
      debugPrint('❌ Ошибка получения Spotify token: $e');
      rethrow;
    }
  }
  
  /// Проверить, авторизован ли пользователь через Spotify OAuth
  static Future<bool> isSpotifyConnected() async {
    return await _spotifyAuth.isAuthenticated();
  }

  /// Получить AI-рекомендации с использованием продвинутого алгоритма
  static Future<List<Track>> getAIRecommendations(String mood) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw Exception('Пользователь не авторизован');
    }

    try {
      // 1. Get user pattern (if available)
      final userPattern = await PatternAnalyzer.getUserPattern(user.uid);

      // 2. Get real Spotify tracks for the mood - ВСЕГДА используем реальные треки!
      List<Track> moodTracks = await _getSpotifyTracksForMood(mood);
      debugPrint('✅ Получено ${moodTracks.length} реальных треков из Spotify для "$mood"');

      // 3. If no user pattern yet, return tracks as-is
      if (userPattern == null || !userPattern.isReliable) {
        debugPrint('No reliable pattern yet, returning ${moodTracks.length} tracks for mood: $mood');
        return moodTracks;
      }

      // 4. Get recent track IDs to avoid repetition
      final recentTrackIds = await _getRecentTrackIds(user.uid);

      // 5. Create audio features map
      final audioFeaturesMap = <String, AudioFeatures>{};
      for (var track in moodTracks) {
        if (track.audioFeatures != null) {
          audioFeaturesMap[track.id] = track.audioFeatures!;
        }
      }

      // 6. Rank tracks using advanced algorithm
      final rankedTracks = RecommendationAlgorithm.rankTracks(
        tracks: moodTracks,
        audioFeaturesMap: audioFeaturesMap,
        userPattern: userPattern,
        recentTrackIds: recentTrackIds,
        currentTime: DateTime.now(),
      );

      // 7. Get diverse recommendations
      final recommendations = RecommendationAlgorithm.getDiverseRecommendations(
        rankedTracks: rankedTracks,
        audioFeaturesMap: audioFeaturesMap,
        limit: 20,
      );

      debugPrint('AI Recommendations: ${recommendations.length} tracks '
          '(pattern strength: ${(userPattern.patternStrength * 100).toStringAsFixed(0)}%, '
          'analyzed: ${userPattern.totalTracksAnalyzed} tracks)');

      return recommendations;
    } catch (e) {
      debugPrint('Error in AI recommendations: $e');
      // Fallback to simple mock tracks
      return _getMockTracksForMood(mood);
    }
  }

  /// Get recent track IDs to avoid repetition
  static Future<List<String>> _getRecentTrackIds(String userId) async {
    try {
      final snapshot = await FirebaseFirestore.instance
          .collection('users')
          .doc(userId)
          .collection('listening_history')
          .orderBy('timestamp', descending: true)
          .limit(10)
          .get();

      return snapshot.docs
          .map((doc) => doc.data()['track_id'] as String?)
          .where((id) => id != null)
          .cast<String>()
          .toList();
    } catch (e) {
      debugPrint('Error getting recent tracks: $e');
      return [];
    }
  }

  /// Get real Spotify tracks for mood using seed genres and audio features
  static Future<List<Track>> _getSpotifyTracksForMood(String mood) async {
    final token = await getBestAvailableToken();

    // Map moods to Spotify seed genres and audio features
    String seedGenres;
    Map<String, double> targetFeatures;

    switch (mood.toLowerCase()) {
      case 'energetic':
      case 'power':
      case 'adrenaline':
      case 'workout':
        seedGenres = 'rock,edm,metal';
        targetFeatures = {'energy': 0.9, 'valence': 0.7, 'danceability': 0.8};
        break;
      case 'chill':
      case 'peaceful':
      case 'ambient':
      case 'sleep':
      case 'meditation':
        seedGenres = 'ambient,chill,acoustic';
        targetFeatures = {'energy': 0.3, 'valence': 0.6, 'danceability': 0.4};
        break;
      case 'happy':
      case 'uplifting':
      case 'euphoric':
      case 'sunny':
        seedGenres = 'pop,indie-pop,happy';
        targetFeatures = {'energy': 0.7, 'valence': 0.9, 'danceability': 0.75};
        break;
      case 'party':
      case 'dance':
      case 'club':
        seedGenres = 'dance,edm,party';
        targetFeatures = {'energy': 0.9, 'valence': 0.85, 'danceability': 0.95};
        break;
      case 'focus':
      case 'study':
      case 'work':
      case 'productive':
        seedGenres = 'classical,piano,study';
        targetFeatures = {'energy': 0.5, 'valence': 0.5, 'danceability': 0.3};
        break;
      case 'romantic':
      case 'love':
      case 'dinner':
        seedGenres = 'romance,soul,r-n-b';
        targetFeatures = {'energy': 0.45, 'valence': 0.85, 'danceability': 0.5};
        break;
      case 'running':
      case 'gaming':
        seedGenres = 'electronic,edm,techno';
        targetFeatures = {'energy': 0.9, 'valence': 0.7, 'danceability': 0.75};
        break;
      case 'sad':
      case 'melancholic':
      case 'rainy':
        seedGenres = 'sad,indie,alternative';
        targetFeatures = {'energy': 0.3, 'valence': 0.25, 'danceability': 0.3};
        break;
      case 'lofi':
      case 'reading':
        seedGenres = 'lo-fi,chill,jazz';
        targetFeatures = {'energy': 0.35, 'valence': 0.6, 'danceability': 0.5};
        break;
      case 'latin':
      case 'salsa':
        seedGenres = 'latin,salsa,reggaeton';
        targetFeatures = {'energy': 0.8, 'valence': 0.85, 'danceability': 0.9};
        break;
      case 'jazz':
      case 'jazz_mood':
        seedGenres = 'jazz,blues,soul';
        targetFeatures = {'energy': 0.45, 'valence': 0.65, 'danceability': 0.45};
        break;
      case 'metal':
      case 'aggressive':
        seedGenres = 'metal,hard-rock,punk';
        targetFeatures = {'energy': 0.95, 'valence': 0.4, 'danceability': 0.6};
        break;
      case 'pop':
      case 'pop_vibes':
        seedGenres = 'pop,indie-pop,dance-pop';
        targetFeatures = {'energy': 0.7, 'valence': 0.8, 'danceability': 0.75};
        break;
      case 'kpop':
        seedGenres = 'k-pop,pop,dance';
        targetFeatures = {'energy': 0.85, 'valence': 0.85, 'danceability': 0.9};
        break;
      case 'jpop':
        seedGenres = 'j-pop,j-rock,anime';
        targetFeatures = {'energy': 0.8, 'valence': 0.85, 'danceability': 0.85};
        break;
      default:
        seedGenres = 'pop,rock,indie';
        targetFeatures = {'energy': 0.6, 'valence': 0.6, 'danceability': 0.6};
    }

    // Build recommendations URL with audio features
    final params = {
      'seed_genres': seedGenres,
      'limit': '30',
      'market': 'US',
      'target_energy': targetFeatures['energy'].toString(),
      'target_valence': targetFeatures['valence'].toString(),
      'target_danceability': targetFeatures['danceability'].toString(),
    };

    final queryString = params.entries.map((e) => '${e.key}=${Uri.encodeComponent(e.value)}').join('&');

    final response = await http.get(
      Uri.parse('https://api.spotify.com/v1/recommendations?$queryString'),
      headers: {'Authorization': 'Bearer $token'},
    );

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      final tracks = (data['tracks'] as List).map((item) {
        return TrackModel.fromSpotifyJson(item as Map<String, dynamic>);
      }).toList();

      debugPrint('✅ Spotify recommendations для "$mood": ${tracks.length} треков');
      return tracks;
    } else if (response.statusCode == 404 || response.statusCode == 401) {
      // Fallback to Search API when Recommendations not available
      debugPrint('⚠️ Recommendations API недоступен (${response.statusCode}), используем Search API');
      return await _searchTracksForMood(mood, seedGenres, token);
    } else {
      throw Exception('Recommendations failed: ${response.statusCode}');
    }
  }

  /// Fallback: Search tracks for mood using genre keywords
  static Future<List<Track>> _searchTracksForMood(String mood, String seedGenres, String token) async {
    // Convert seed genres to search queries
    final genres = seedGenres.split(',');
    List<Track> allTracks = [];

    for (final genre in genres) {
      try {
        final searchQuery = Uri.encodeComponent('genre:$genre');
        final response = await http.get(
          Uri.parse('https://api.spotify.com/v1/search?q=$searchQuery&type=track&limit=20&market=US'),
          headers: {'Authorization': 'Bearer $token'},
        );

        if (response.statusCode == 200) {
          final data = jsonDecode(response.body);
          final items = data['tracks']['items'] as List;
          
          for (final item in items) {
            allTracks.add(TrackModel.fromSpotifyJson(item as Map<String, dynamic>));
          }
        }
      } catch (e) {
        debugPrint('Error searching genre $genre: $e');
      }
    }

    // Remove duplicates by ID
    final seen = <String>{};
    allTracks = allTracks.where((track) => seen.add(track.id)).toList();
    
    // Shuffle for variety
    allTracks.shuffle();
    
    debugPrint('✅ Search fallback для "$mood": ${allTracks.length} треков');
    return allTracks.take(50).toList();
  }

  /// Получить популярные рекомендации для главного экрана
  static Future<List<Track>> getPopularRecommendations() async {
    final token = await getBestAvailableToken();

    // Используем несколько популярных жанров для разнообразия
    final seedGenres = 'pop,rock,hip-hop,indie,electronic';
    final params = {
      'seed_genres': seedGenres,
      'limit': '50',
      'market': 'US',
      'target_popularity': '70', // Популярные треки
    };

    final queryString = params.entries.map((e) => '${e.key}=${Uri.encodeComponent(e.value)}').join('&');

    try {
      final response = await http.get(
        Uri.parse('https://api.spotify.com/v1/recommendations?$queryString'),
        headers: {'Authorization': 'Bearer $token'},
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final tracks = (data['tracks'] as List).map((item) {
          return TrackModel.fromSpotifyJson(item as Map<String, dynamic>);
        }).toList();

        debugPrint('✅ Загружено ${tracks.length} популярных рекомендаций');
        return tracks;
      } else if (response.statusCode == 404 || response.statusCode == 401) {
        // Fallback to Search API
        debugPrint('⚠️ Recommendations API недоступен, используем Search API');
        return await _searchTracksForMood('popular', seedGenres, token);
      } else {
        debugPrint('⚠️ Ошибка получения рекомендаций: ${response.statusCode}');
        return await _searchTracksForMood('popular', seedGenres, token);
      }
    } catch (e) {
      debugPrint('❌ Ошибка получения популярных рекомендаций: $e');
      // Try search as fallback
      try {
        return await _searchTracksForMood('popular', 'pop,rock,hip-hop', token);
      } catch (e2) {
        return [];
      }
    }
  }

  /// Mock треки для разных настроений
  static List<Track> _getMockTracksForMood(String mood) {
    switch (mood.toLowerCase()) {
      case 'chill':
        return _generateChillTracks();
      case 'energetic':
        return _generateEnergeticTracks();
      case 'happy':
        return _generateHappyTracks();
      case 'focus':
        return _generateFocusTracks();
      case 'party':
        return _generatePartyTracks();
      case 'workout':
        return _generateWorkoutTracks();
      case 'sleep':
        return _generateSleepTracks();
      case 'romantic':
        return _generateRomanticTracks();
      default:
        return _generateChillTracks();
    }
  }

  /// Generate diverse chill tracks
  static List<Track> _generateChillTracks() {
    return [
      TrackModel(
        id: 'mock_chill_1',
        name: 'Sunset Dreams',
        artist: 'Ambient Artist',
        imageUrl: 'https://via.placeholder.com/300/667eea/ffffff?text=Chill+1',
        spotifyUri: 'spotify:track:mock1',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-1.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_chill_1',
          energy: 0.3,
          valence: 0.6,
          danceability: 0.4,
          tempo: 85,
          acousticness: 0.7,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_chill_2',
        name: 'Ocean Waves',
        artist: 'Relaxation Band',
        imageUrl: 'https://via.placeholder.com/300/667eea/ffffff?text=Chill+2',
        spotifyUri: 'spotify:track:mock2',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-2.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_chill_2',
          energy: 0.25,
          valence: 0.7,
          danceability: 0.35,
          tempo: 78,
          acousticness: 0.8,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_chill_3',
        name: 'Moonlight Melody',
        artist: 'Calm Collective',
        imageUrl: 'https://via.placeholder.com/300/667eea/ffffff?text=Chill+3',
        spotifyUri: 'spotify:track:mock3',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-3.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_chill_3',
          energy: 0.28,
          valence: 0.65,
          danceability: 0.38,
          tempo: 82,
          acousticness: 0.75,
          mode: 0,
        ),
      ),
      TrackModel(
        id: 'mock_chill_4',
        name: 'Floating Clouds',
        artist: 'Serenity Now',
        imageUrl: 'https://via.placeholder.com/300/667eea/ffffff?text=Chill+4',
        spotifyUri: 'spotify:track:mock_c4',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-4.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_chill_4',
          energy: 0.22,
          valence: 0.55,
          danceability: 0.32,
          tempo: 72,
          acousticness: 0.85,
          mode: 0,
        ),
      ),
      TrackModel(
        id: 'mock_chill_5',
        name: 'Gentle Rain',
        artist: 'Nature Sounds',
        imageUrl: 'https://via.placeholder.com/300/667eea/ffffff?text=Chill+5',
        spotifyUri: 'spotify:track:mock_c5',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-5.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_chill_5',
          energy: 0.18,
          valence: 0.5,
          danceability: 0.3,
          tempo: 68,
          acousticness: 0.95,
          mode: 1,
        ),
      ),
    ];
  }

  /// Generate energetic tracks
  static List<Track> _generateEnergeticTracks() {
    return [
      TrackModel(
        id: 'mock_energy_1',
        name: 'Electric Thunder',
        artist: 'Power Surge',
        imageUrl: 'https://via.placeholder.com/300/f97316/ffffff?text=Energy+1',
        spotifyUri: 'spotify:track:mock4',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-6.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_energy_1',
          energy: 0.92,
          valence: 0.75,
          danceability: 0.85,
          tempo: 140,
          acousticness: 0.1,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_energy_2',
        name: 'Adrenaline Rush',
        artist: 'High Voltage',
        imageUrl: 'https://via.placeholder.com/300/f97316/ffffff?text=Energy+2',
        spotifyUri: 'spotify:track:mock5',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-7.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_energy_2',
          energy: 0.88,
          valence: 0.8,
          danceability: 0.82,
          tempo: 135,
          acousticness: 0.15,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_energy_3',
        name: 'Turbo Mode',
        artist: 'Fast Lane',
        imageUrl: 'https://via.placeholder.com/300/f97316/ffffff?text=Energy+3',
        spotifyUri: 'spotify:track:mock6',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-8.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_energy_3',
          energy: 0.9,
          valence: 0.78,
          danceability: 0.88,
          tempo: 145,
          acousticness: 0.08,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_energy_4',
        name: 'Velocity',
        artist: 'Speed Demons',
        imageUrl: 'https://via.placeholder.com/300/f97316/ffffff?text=Energy+4',
        spotifyUri: 'spotify:track:mock_e4',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-9.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_energy_4',
          energy: 0.95,
          valence: 0.82,
          danceability: 0.9,
          tempo: 150,
          acousticness: 0.05,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_energy_5',
        name: 'Rocket Fuel',
        artist: 'Nitro Boost',
        imageUrl: 'https://via.placeholder.com/300/f97316/ffffff?text=Energy+5',
        spotifyUri: 'spotify:track:mock_e5',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-10.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_energy_5',
          energy: 0.93,
          valence: 0.85,
          danceability: 0.87,
          tempo: 142,
          acousticness: 0.12,
          mode: 1,
        ),
      ),
    ];
  }

  /// Generate happy tracks
  static List<Track> _generateHappyTracks() {
    return [
      TrackModel(
        id: 'mock_happy_1',
        name: 'Sunshine Vibes',
        artist: 'Happy Squad',
        imageUrl: 'https://via.placeholder.com/300/fbbf24/ffffff?text=Happy+1',
        spotifyUri: 'spotify:track:mock7',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-11.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_happy_1',
          energy: 0.65,
          valence: 0.95,
          danceability: 0.75,
          tempo: 115,
          acousticness: 0.3,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_happy_2',
        name: 'Good Morning',
        artist: 'Smile More',
        imageUrl: 'https://via.placeholder.com/300/fbbf24/ffffff?text=Happy+2',
        spotifyUri: 'spotify:track:mock8',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-12.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_happy_2',
          energy: 0.7,
          valence: 0.92,
          danceability: 0.78,
          tempo: 120,
          acousticness: 0.25,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_happy_3',
        name: 'Joy Ride',
        artist: 'Positive Vibes',
        imageUrl: 'https://via.placeholder.com/300/fbbf24/ffffff?text=Happy+3',
        spotifyUri: 'spotify:track:mock9',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-13.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_happy_3',
          energy: 0.68,
          valence: 0.88,
          danceability: 0.72,
          tempo: 118,
          acousticness: 0.35,
          mode: 1,
        ),
      ),
    ];
  }

  /// Generate focus tracks
  static List<Track> _generateFocusTracks() {
    return [
      TrackModel(
        id: 'mock_focus_1',
        name: 'Deep Concentration',
        artist: 'Study Beats',
        imageUrl: 'https://via.placeholder.com/300/a855f7/ffffff?text=Focus+1',
        spotifyUri: 'spotify:track:mock10',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-14.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_focus_1',
          energy: 0.45,
          valence: 0.5,
          danceability: 0.5,
          tempo: 95,
          acousticness: 0.6,
          instrumentalness: 0.8,
          mode: 0,
        ),
      ),
      TrackModel(
        id: 'mock_focus_2',
        name: 'Mind Flow',
        artist: 'Productivity Tunes',
        imageUrl: 'https://via.placeholder.com/300/a855f7/ffffff?text=Focus+2',
        spotifyUri: 'spotify:track:mock11',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-15.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_focus_2',
          energy: 0.4,
          valence: 0.55,
          danceability: 0.45,
          tempo: 90,
          acousticness: 0.65,
          instrumentalness: 0.85,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_focus_3',
        name: 'Zen Workspace',
        artist: 'Focus Masters',
        imageUrl: 'https://via.placeholder.com/300/a855f7/ffffff?text=Focus+3',
        spotifyUri: 'spotify:track:mock12',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-1.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_focus_3',
          energy: 0.38,
          valence: 0.48,
          danceability: 0.42,
          tempo: 88,
          acousticness: 0.7,
          instrumentalness: 0.9,
          mode: 0,
        ),
      ),
    ];
  }

  /// Generate party tracks
  static List<Track> _generatePartyTracks() {
    return [
      TrackModel(
        id: 'mock_party_1',
        name: 'Dance All Night',
        artist: 'DJ Hype',
        imageUrl: 'https://via.placeholder.com/300/ec4899/ffffff?text=Party+1',
        spotifyUri: 'spotify:track:mock13',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-2.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_party_1',
          energy: 0.95,
          valence: 0.85,
          danceability: 0.95,
          tempo: 128,
          acousticness: 0.05,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_party_2',
        name: 'Bass Drop',
        artist: 'Club Master',
        imageUrl: 'https://via.placeholder.com/300/ec4899/ffffff?text=Party+2',
        spotifyUri: 'spotify:track:mock14',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-3.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_party_2',
          energy: 0.98,
          valence: 0.88,
          danceability: 0.92,
          tempo: 130,
          acousticness: 0.03,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_party_3',
        name: 'Weekend Fever',
        artist: 'Night Owls',
        imageUrl: 'https://via.placeholder.com/300/ec4899/ffffff?text=Party+3',
        spotifyUri: 'spotify:track:mock15',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-4.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_party_3',
          energy: 0.97,
          valence: 0.9,
          danceability: 0.97,
          tempo: 132,
          acousticness: 0.02,
          mode: 1,
        ),
      ),
    ];
  }

  /// Generate workout tracks
  static List<Track> _generateWorkoutTracks() {
    return [
      TrackModel(
        id: 'mock_workout_1',
        name: 'Beast Mode',
        artist: 'Gym Motivation',
        imageUrl: 'https://via.placeholder.com/300/ef4444/ffffff?text=Workout+1',
        spotifyUri: 'spotify:track:mock_w1',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-5.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_workout_1',
          energy: 0.98,
          valence: 0.7,
          danceability: 0.8,
          tempo: 155,
          acousticness: 0.05,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_workout_2',
        name: 'Power Hour',
        artist: 'Fitness Beats',
        imageUrl: 'https://via.placeholder.com/300/ef4444/ffffff?text=Workout+2',
        spotifyUri: 'spotify:track:mock_w2',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-6.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_workout_2',
          energy: 0.96,
          valence: 0.75,
          danceability: 0.85,
          tempo: 150,
          acousticness: 0.03,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_workout_3',
        name: 'Maximum Effort',
        artist: 'Training Zone',
        imageUrl: 'https://via.placeholder.com/300/ef4444/ffffff?text=Workout+3',
        spotifyUri: 'spotify:track:mock_w3',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-7.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_workout_3',
          energy: 0.99,
          valence: 0.8,
          danceability: 0.82,
          tempo: 160,
          acousticness: 0.02,
          mode: 1,
        ),
      ),
    ];
  }

  /// Generate sleep tracks
  static List<Track> _generateSleepTracks() {
    return [
      TrackModel(
        id: 'mock_sleep_1',
        name: 'Deep Rest',
        artist: 'Sleep Therapy',
        imageUrl: 'https://via.placeholder.com/300/4f46e5/ffffff?text=Sleep+1',
        spotifyUri: 'spotify:track:mock_s1',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-8.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_sleep_1',
          energy: 0.15,
          valence: 0.4,
          danceability: 0.2,
          tempo: 60,
          acousticness: 0.9,
          instrumentalness: 0.95,
          mode: 0,
        ),
      ),
      TrackModel(
        id: 'mock_sleep_2',
        name: 'Night Whispers',
        artist: 'Dreamscape',
        imageUrl: 'https://via.placeholder.com/300/4f46e5/ffffff?text=Sleep+2',
        spotifyUri: 'spotify:track:mock_s2',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-9.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_sleep_2',
          energy: 0.12,
          valence: 0.35,
          danceability: 0.18,
          tempo: 55,
          acousticness: 0.95,
          instrumentalness: 0.98,
          mode: 0,
        ),
      ),
      TrackModel(
        id: 'mock_sleep_3',
        name: 'Peaceful Slumber',
        artist: 'Calm Nights',
        imageUrl: 'https://via.placeholder.com/300/4f46e5/ffffff?text=Sleep+3',
        spotifyUri: 'spotify:track:mock_s3',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-10.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_sleep_3',
          energy: 0.1,
          valence: 0.3,
          danceability: 0.15,
          tempo: 50,
          acousticness: 0.98,
          instrumentalness: 1.0,
          mode: 0,
        ),
      ),
    ];
  }

  /// Generate romantic tracks
  static List<Track> _generateRomanticTracks() {
    return [
      TrackModel(
        id: 'mock_romantic_1',
        name: 'Love Story',
        artist: 'Romance Band',
        imageUrl: 'https://via.placeholder.com/300/f472b6/ffffff?text=Romantic+1',
        spotifyUri: 'spotify:track:mock_r1',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-11.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_romantic_1',
          energy: 0.45,
          valence: 0.85,
          danceability: 0.6,
          tempo: 100,
          acousticness: 0.6,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_romantic_2',
        name: 'Heartbeat',
        artist: 'Love Notes',
        imageUrl: 'https://via.placeholder.com/300/f472b6/ffffff?text=Romantic+2',
        spotifyUri: 'spotify:track:mock_r2',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-12.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_romantic_2',
          energy: 0.5,
          valence: 0.9,
          danceability: 0.65,
          tempo: 105,
          acousticness: 0.55,
          mode: 1,
        ),
      ),
      TrackModel(
        id: 'mock_romantic_3',
        name: 'Forever Yours',
        artist: 'Sweet Melodies',
        imageUrl: 'https://via.placeholder.com/300/f472b6/ffffff?text=Romantic+3',
        spotifyUri: 'spotify:track:mock_r3',
        previewUrl: 'https://www.soundhelix.com/examples/mp3/SoundHelix-Song-13.mp3',
        audioFeatures: AudioFeatures(
          id: 'mock_romantic_3',
          energy: 0.48,
          valence: 0.88,
          danceability: 0.58,
          tempo: 98,
          acousticness: 0.65,
          mode: 1,
        ),
      ),
    ];
  }

  /// Добавить трек в избранное
  static Future<void> addToFavorites(Track track) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw Exception('Пользователь не авторизован');
    }

    try {
      final docData = TrackModel.fromEntity(track).toFirestore();
      docData['added_at'] = FieldValue.serverTimestamp();

      await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .collection('favorites')
          .doc(track.id)
          .set(docData);
    } catch (e) {
      throw Exception('Ошибка добавления в избранное: $e');
    }
  }

  /// Получить список избранных треков
  static Future<List<Map<String, dynamic>>> getFavorites() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      return [];
    }

    try {
      final snapshot = await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .collection('favorites')
          .orderBy('added_at', descending: true)
          .limit(50)
          .get();

      return snapshot.docs.map((doc) {
        final data = doc.data();
        data['doc_id'] = doc.id;
        return data;
      }).toList();
    } catch (e) {
      debugPrint('Error getting favorites: $e');
      return [];
    }
  }

  /// Получить историю прослушиваний
  static Future<List<Map<String, dynamic>>> getListeningHistory() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      return [];
    }

    try {
      final snapshot = await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .collection('listening_history')
          .orderBy('timestamp', descending: true)
          .limit(50)
          .get();

      return snapshot.docs.map((doc) {
        final data = doc.data();
        data['doc_id'] = doc.id;
        return data;
      }).toList();
    } catch (e) {
      debugPrint('Error getting listening history: $e');
      return [];
    }
  }

  /// Удалить трек из избранного
  static Future<void> removeFromFavorites(String trackId) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw Exception('Пользователь не авторизован');
    }

    try {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .collection('favorites')
          .doc(trackId)
          .delete();
    } catch (e) {
      throw Exception('Ошибка удаления из избранного: $e');
    }
  }

  /// Добавить трек в историю прослушиваний
  static Future<void> addToHistory(Track track) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    try {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .collection('listening_history')
          .add({
        'track_id': track.id,
        'track_name': track.name,
        'artist': track.artist,
        'timestamp': FieldValue.serverTimestamp(),
      });

      // Удаляем старую историю (храним только последние 50)
      final oldDocs = await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .collection('listening_history')
          .orderBy('timestamp', descending: true)
          .get();

      if (oldDocs.docs.length > 50) {
        for (int i = 50; i < oldDocs.docs.length; i++) {
          await oldDocs.docs[i].reference.delete();
        }
      }
    } catch (e) {
      // Не критичная ошибка, просто логируем (ИСПРАВЛЕНО: debugPrint вместо print)
      if (kDebugMode) {
        debugPrint('Warning: Failed to add to history: $e');
      }
    }
  }

  /// Получить актуальный токен (с обновлением если нужно)
  static Future<String?> getValidSpotifyToken() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return null;

    try {
      final doc = await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .get();

      if (!doc.exists) return null;

      final data = doc.data()!;
      final expiresAt = data['token_expires_at'];

      // Проверяем, не протух ли токен
      if (expiresAt != null && expiresAt is Timestamp) {
        final expiry = expiresAt.toDate();
        final now = DateTime.now();

        // Если токен протухает в течение 5 минут - обновляем
        if (now.isAfter(expiry.subtract(const Duration(minutes: 5)))) {
          return await _refreshSpotifyToken(user.uid, data['spotify_refresh_token']);
        }
      }

      return data['spotify_access_token'];
    } catch (e) {
      // ИСПРАВЛЕНО: debugPrint вместо print
      if (kDebugMode) {
        debugPrint('Error getting token: $e');
      }
      return null;
    }
  }

  /// Обновить Spotify токен через refresh token
  static Future<String?> _refreshSpotifyToken(String userId, String refreshToken) async {
    const clientId = '0c4284170a4f4c68a4834dc317e6bd11';
    // NOTE: В продакшене Client Secret должен быть в Cloud Function!

    try {
      final response = await http.post(
        Uri.parse('https://accounts.spotify.com/api/token'),
        headers: {
          'Content-Type': 'application/x-www-form-urlencoded',
        },
        body: {
          'grant_type': 'refresh_token',
          'refresh_token': refreshToken,
          'client_id': clientId,
        },
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final newAccessToken = data['access_token'];

        // Сохраняем новый токен
        await FirebaseFirestore.instance
            .collection('users')
            .doc(userId)
            .update({
          'spotify_access_token': newAccessToken,
          'token_expires_at': DateTime.now().add(const Duration(hours: 1)),
        });

        return newAccessToken;
      }
    } catch (e) {
      // ИСПРАВЛЕНО: debugPrint вместо print
      if (kDebugMode) {
        debugPrint('Error refreshing token: $e');
      }
    }

    return null;
  }

  /// Fetch audio features for a track from Spotify API
  static Future<AudioFeatures?> getAudioFeatures(String trackId) async {
    // Skip mock/invalid track IDs
    if (trackId.isEmpty || trackId.startsWith('mock_')) {
      return null;
    }

    try {
      // Use best available token (user token if available, fallback to client credentials)
      final token = await getBestAvailableToken();

      final response = await http.get(
        Uri.parse('https://api.spotify.com/v1/audio-features/$trackId'),
        headers: {
          'Authorization': 'Bearer $token',
        },
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        return AudioFeaturesModel.fromSpotifyJson(data);
      } else if (response.statusCode == 403) {
        // Audio features endpoint might require specific scope or the track doesn't have features
        debugPrint('⚠️ Audio features not available for track $trackId (403)');
        return null;
      } else if (response.statusCode == 404) {
        // Track not found or no audio features available
        debugPrint('⚠️ No audio features for track $trackId (404)');
        return null;
      } else if (response.statusCode == 401) {
        // Token expired - clear cache and retry once
        _cachedClientToken = null;
        _clientTokenExpiry = null;
        final newToken = await getBestAvailableToken();
        final retryResponse = await http.get(
          Uri.parse('https://api.spotify.com/v1/audio-features/$trackId'),
          headers: {'Authorization': 'Bearer $newToken'},
        );
        if (retryResponse.statusCode == 200) {
          final data = jsonDecode(retryResponse.body);
          return AudioFeaturesModel.fromSpotifyJson(data);
        }
        debugPrint('⚠️ Audio features fetch failed after retry: ${retryResponse.statusCode}');
        return null;
      } else {
        debugPrint('Failed to fetch audio features: ${response.statusCode}');
        return null;
      }
    } catch (e) {
      debugPrint('Error fetching audio features: $e');
      return null;
    }
  }

  /// Fetch audio features for multiple tracks at once
  static Future<Map<String, AudioFeatures>> getMultipleAudioFeatures(
    List<String> trackIds,
  ) async {
    if (trackIds.isEmpty) return {};

    // Filter out mock/invalid track IDs
    final validIds = trackIds
        .where((id) => id.isNotEmpty && !id.startsWith('mock_'))
        .toList();

    if (validIds.isEmpty) return {};

    try {
      // Use best available token
      final token = await getBestAvailableToken();

      // Spotify API allows up to 100 track IDs
      final ids = validIds.take(100).join(',');

      final response = await http.get(
        Uri.parse('https://api.spotify.com/v1/audio-features?ids=$ids'),
        headers: {
          'Authorization': 'Bearer $token',
        },
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final features = <String, AudioFeatures>{};

        for (var item in (data['audio_features'] as List)) {
          if (item != null) {
            final audioFeature = AudioFeaturesModel.fromSpotifyJson(item);
            features[audioFeature.id] = audioFeature;
          }
        }

        return features;
      } else if (response.statusCode == 401) {
        // Token expired - clear cache and retry once
        _cachedClientToken = null;
        _clientTokenExpiry = null;
        final newToken = await getBestAvailableToken();
        final retryResponse = await http.get(
          Uri.parse('https://api.spotify.com/v1/audio-features?ids=$ids'),
          headers: {'Authorization': 'Bearer $newToken'},
        );
        if (retryResponse.statusCode == 200) {
          final data = jsonDecode(retryResponse.body);
          final features = <String, AudioFeatures>{};
          for (var item in (data['audio_features'] as List)) {
            if (item != null) {
              final audioFeature = AudioFeaturesModel.fromSpotifyJson(item);
              features[audioFeature.id] = audioFeature;
            }
          }
          return features;
        }
        debugPrint('⚠️ Multiple audio features fetch failed after retry: ${retryResponse.statusCode}');
        return {};
      } else {
        debugPrint('Failed to fetch audio features: ${response.statusCode}');
        return {};
      }
    } catch (e) {
      debugPrint('Error fetching multiple audio features: $e');
      return {};
    }
  }

  /// Search tracks on Spotify
  /// Returns all tracks, prioritizing those with preview URLs
  /// Since we have YouTube fallback, tracks without preview can still be played
  static Future<List<Track>> searchTracks(String query, {int limit = 50}) async {
    try {
      // Use best available token
      final token = await getBestAvailableToken();

      final encodedQuery = Uri.encodeComponent(query);

      // Search in US market first (best availability)
      final response = await http.get(
        Uri.parse('https://api.spotify.com/v1/search?q=$encodedQuery&type=track&limit=$limit&market=US'),
        headers: {
          'Authorization': 'Bearer $token',
        },
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final items = data['tracks']['items'] as List;

        // Convert all tracks
        List<Track> allTracks = items
            .map((item) => TrackModel.fromSpotifyJson(item as Map<String, dynamic>))
            .toList();

        // Sort: tracks with preview first, then without
        allTracks.sort((a, b) {
          final aHasPreview = a.previewUrl != null && a.previewUrl!.isNotEmpty;
          final bHasPreview = b.previewUrl != null && b.previewUrl!.isNotEmpty;
          if (aHasPreview && !bHasPreview) return -1;
          if (!aHasPreview && bHasPreview) return 1;
          return 0;
        });

        final withPreview = allTracks.where((t) => t.previewUrl != null && t.previewUrl!.isNotEmpty).length;
        debugPrint('✅ Найдено ${allTracks.length} треков для "$query" ($withPreview с preview)');
        return allTracks;
      } else if (response.statusCode == 401) {
        // Token expired - clear cache and retry
        _cachedClientToken = null;
        _clientTokenExpiry = null;
        final newToken = await getBestAvailableToken();
        final retryResponse = await http.get(
          Uri.parse('https://api.spotify.com/v1/search?q=$encodedQuery&type=track&limit=$limit&market=US'),
          headers: {'Authorization': 'Bearer $newToken'},
        );
        if (retryResponse.statusCode == 200) {
          final data = jsonDecode(retryResponse.body);
          final items = data['tracks']['items'] as List;
          List<Track> allTracks = items
              .map((item) => TrackModel.fromSpotifyJson(item as Map<String, dynamic>))
              .toList();
          allTracks.sort((a, b) {
            final aHasPreview = a.previewUrl != null && a.previewUrl!.isNotEmpty;
            final bHasPreview = b.previewUrl != null && b.previewUrl!.isNotEmpty;
            if (aHasPreview && !bHasPreview) return -1;
            if (!aHasPreview && bHasPreview) return 1;
            return 0;
          });
          return allTracks;
        }
        throw Exception('Search failed after retry: ${retryResponse.statusCode}');
      } else {
        throw Exception('Search failed: ${response.statusCode}');
      }
    } catch (e) {
      debugPrint('❌ Error searching tracks: $e');
      rethrow;
    }
  }
}
