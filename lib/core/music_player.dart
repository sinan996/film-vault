import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart' hide Track;

import 'music.dart';

/// 全局音乐播放控制器：队列、切歌、自动连播下一首。
/// 与视频播放器互不干扰（各自独立的 media_kit Player 实例）。
class MusicController extends ChangeNotifier {
  final Player _player = Player();
  final List<StreamSubscription<dynamic>> _subs = [];

  List<Track> queue = const [];
  int index = -1;
  bool playing = false;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;

  MusicController() {
    _subs.add(_player.stream.playing.listen((v) {
      playing = v;
      notifyListeners();
    }));
    _subs.add(_player.stream.position.listen((v) {
      position = v;
      notifyListeners();
    }));
    _subs.add(_player.stream.duration.listen((v) {
      duration = v;
      notifyListeners();
    }));
    _subs.add(_player.stream.completed.listen((done) {
      if (done) unawaitedNext();
    }));
  }

  bool get hasTrack => index >= 0 && index < queue.length;
  Track? get current => hasTrack ? queue[index] : null;
  bool get hasNext => index >= 0 && index < queue.length - 1;
  bool get hasPrev => index > 0;

  Future<void> playQueue(List<Track> tracks, int start) async {
    if (tracks.isEmpty || start < 0 || start >= tracks.length) return;
    queue = List.of(tracks);
    index = start;
    notifyListeners();
    await _openCurrent();
  }

  Future<void> _openCurrent() async {
    final t = current;
    if (t == null) return;
    position = Duration.zero;
    duration = Duration.zero;
    notifyListeners();
    await _player.open(Media(t.url));
  }

  Future<void> toggle() async {
    if (!hasTrack) return;
    await _player.playOrPause();
  }

  /// 只暂停（睡眠定时到时用：已暂停时不反弹成播放）。
  Future<void> pause() async {
    if (!playing) return;
    await _player.pause();
  }

  Future<void> next() async {
    if (!hasNext) return;
    index++;
    notifyListeners();
    await _openCurrent();
  }

  void unawaitedNext() {
    if (hasNext) {
      next();
    } else {
      playing = false;
      notifyListeners();
    }
  }

  Future<void> prev() async {
    if (!hasPrev) return;
    index--;
    notifyListeners();
    await _openCurrent();
  }

  Future<void> seek(Duration to) => _player.seek(to);

  Future<void> stopAndClear() async {
    await _player.stop();
    queue = const [];
    index = -1;
    playing = false;
    position = Duration.zero;
    duration = Duration.zero;
    notifyListeners();
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    super.dispose();
  }
}
