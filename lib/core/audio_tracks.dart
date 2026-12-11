/// 音轨/声道切换（v18 G3，第 5 项）纯逻辑：
///
/// media_kit（libmpv）能力以实际 API 为准：
/// - 可用音轨来自 `Player.state.tracks.audio` / `Player.stream.tracks`，
///   每条是 [AudioTrack]（id / title / language / channels / isDefault）；
/// - 切换用 `Player.setAudioTrack(track)`，传回同一条 track 对象即可；
/// - `AudioTrack('auto', …)` / `AudioTrack('no', …)` 是 mpv 的伪轨
///   （自动 / 静音），不列给用户选；`isDefault` 的那条是当前默认音轨。
///
/// 能力边界（写清并回落）：
/// - 原生端（Android / iOS / Windows / macOS / Linux，走 libmpv）支持
///   多音轨切换；Web 端 media_kit 走 <video>/hls.js，[AudioTrack] 列表
///   拿不到真实多轨、setAudioTrack 也切不动，播放页在 Web 端不显示
///   音轨入口（见 player_page.dart 的 _audioTrackSwitchSupported）。
/// - 单音轨（过滤伪轨后 ≤ 1 条）时不显示入口；多音轨片才显示。
/// - HLS 主列表里没写音轨信息（只有一路音频）的源同样只有一条，
///   不显示入口——不是 bug，是源本身只有一路音轨。
library;

import 'package:media_kit/media_kit.dart';

/// media_kit 的伪轨 id：自动选轨 / 禁用音频，不列给用户选。
const _pseudoAudioTrackIds = {'auto', 'no'};

/// 是否伪轨（自动 / 静音），不参与用户可选列表。
bool isPseudoAudioTrack(AudioTrack track) =>
    _pseudoAudioTrackIds.contains(track.id);

/// 用户可选的真实音轨：去掉 auto/no 伪轨；去重（同 id 只留一条）。
List<AudioTrack> selectableAudioTracks(List<AudioTrack> tracks) {
  final seen = <String>{};
  return tracks
      .where((t) => !isPseudoAudioTrack(t))
      .where((t) => seen.add(t.id))
      .toList();
}

/// 是否值得显示音轨入口：可选音轨 ≥ 2 条才显示。
bool shouldShowAudioTrackEntry(List<AudioTrack> tracks) =>
    selectableAudioTracks(tracks).length > 1;

/// 音轨菜单主标签：优先标题，其次语言名，最后用 id 兜底。
/// 声道数已知时追加（如“5.1 声道”），用户一眼分清同语言多轨。
String audioTrackLabel(AudioTrack track) {
  final base = (track.title?.trim().isNotEmpty ?? false)
      ? track.title!.trim()
      : (track.language?.trim().isNotEmpty ?? false)
          ? track.language!.trim()
          : '音轨 ${track.id}';
  final channels = track.channelscount;
  if (channels != null && channels > 0) {
    return '$base · $channels 声道';
  }
  return base;
}

/// 音轨副标签：语言 + 编解码/声道信息（有才显示），用于菜单第二行。
String audioTrackDetail(AudioTrack track) {
  final parts = <String>[];
  if (track.language?.trim().isNotEmpty ?? false) {
    parts.add(track.language!.trim());
  }
  if (track.codec?.trim().isNotEmpty ?? false) {
    parts.add(track.codec!.trim());
  }
  if (track.channels?.trim().isNotEmpty ?? false) {
    parts.add(track.channels!.trim());
  }
  return parts.join(' · ');
}

/// 在可选列表里找当前音轨：按 id 找；找不到（换集后旧 id 不在了）
/// 时回落默认轨（isDefault 的那条），再没有就回列表首条，空列表回 null。
AudioTrack? resolveCurrentAudioTrack(
  List<AudioTrack> tracks,
  String? currentId,
) {
  final selectable = selectableAudioTracks(tracks);
  if (selectable.isEmpty) return null;
  if (currentId != null) {
    for (final t in selectable) {
      if (t.id == currentId) return t;
    }
  }
  for (final t in selectable) {
    if (t.isDefault ?? false) return t;
  }
  return selectable.first;
}
