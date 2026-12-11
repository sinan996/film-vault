/// 弹幕：Bilibili 格式 XML 解析 + 播放浮层渲染。
/// 弹幕文件格式：<d p="时间秒,模式,字号,颜色,发送时间,池,用户,行号">文本</d>
/// 模式 1/2/3=滚动，4=底部，5=顶部。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:xml/xml.dart';

class DanmakuItem {
  final double timeSec;
  final String text;
  final Color color;
  final int mode;

  const DanmakuItem({
    required this.timeSec,
    required this.text,
    required this.color,
    required this.mode,
  });

  bool get isScroll => mode >= 1 && mode <= 3;
  bool get isTop => mode == 5;
  bool get isBottom => mode == 4;
}

class DanmakuParser {
  static List<DanmakuItem> parseBilibiliXml(String xmlText) {
    final doc = XmlDocument.parse(xmlText);
    final out = <DanmakuItem>[];
    for (final d in doc.findAllElements('d')) {
      final p = (d.getAttribute('p') ?? '').split(',');
      if (p.isEmpty) continue;
      final time = double.tryParse(p[0]) ?? 0;
      final mode = p.length > 1 ? (int.tryParse(p[1]) ?? 1) : 1;
      final colorVal = p.length > 3 ? (int.tryParse(p[3]) ?? 16777215) : 16777215;
      final text = d.innerText.trim();
      if (text.isEmpty) continue;
      out.add(DanmakuItem(
        timeSec: time,
        text: text,
        color: Color(0xFF000000 | colorVal),
        mode: mode,
      ));
    }
    out.sort((a, b) => a.timeSec.compareTo(b.timeSec));
    return out;
  }
}

/// 弹幕密度档：低 0.5 / 中 1.0 / 高 1.5，控制同时在屏滚动条数
///（上限轨道数按密度缩放，见 danmakuMaxScrollLanes）。
enum DanmakuDensity { low, medium, high }

extension DanmakuDensityLabel on DanmakuDensity {
  String get label => switch (this) {
    DanmakuDensity.low => '低',
    DanmakuDensity.medium => '中',
    DanmakuDensity.high => '高',
  };

  double get scale => switch (this) {
    DanmakuDensity.low => 0.5,
    DanmakuDensity.medium => 1.0,
    DanmakuDensity.high => 1.5,
  };
}

/// 弹幕设置（全局，随播放设置同一份落盘同步）：
/// 总开关、密度三档、字号缩放三档（0.8/1.0/1.25）、屏蔽词列表。
class DanmakuSettings {
  bool enabled;
  DanmakuDensity density;
  double fontSizeScale;
  final List<String> blockedWords;

  DanmakuSettings({
    this.enabled = true,
    this.density = DanmakuDensity.medium,
    this.fontSizeScale = 1.0,
    List<String>? blockedWords,
  }) : blockedWords = blockedWords ?? [];

  DanmakuSettings copyWith({
    bool? enabled,
    DanmakuDensity? density,
    double? fontSizeScale,
    List<String>? blockedWords,
  }) {
    return DanmakuSettings(
      enabled: enabled ?? this.enabled,
      density: density ?? this.density,
      fontSizeScale: fontSizeScale ?? this.fontSizeScale,
      blockedWords: blockedWords ?? List.of(this.blockedWords),
    );
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'density': density.index,
    'fontSizeScale': fontSizeScale,
    'blockedWords': blockedWords,
  };

  factory DanmakuSettings.fromJson(Map<String, dynamic> j) {
    final rawWords = j['blockedWords'];
    final words = <String>[];
    if (rawWords is List) {
      for (final w in rawWords) {
        final s = w.toString().trim();
        if (s.isNotEmpty) words.add(s);
      }
    }
    final densityIdx = j['density'] is num
        ? (j['density'] as num).toInt()
        : int.tryParse(j['density']?.toString() ?? '') ?? 1;
    final scale = (j['fontSizeScale'] is num)
        ? (j['fontSizeScale'] as num).toDouble()
        : double.tryParse(j['fontSizeScale']?.toString() ?? '') ?? 1.0;
    return DanmakuSettings(
      enabled: j['enabled'] is bool ? j['enabled'] as bool : true,
      density: densityIdx >= 0 && densityIdx < DanmakuDensity.values.length
          ? DanmakuDensity.values[densityIdx]
          : DanmakuDensity.medium,
      fontSizeScale: scale.clamp(0.5, 2.0),
      blockedWords: words,
    );
  }
}

/// 屏蔽词过滤（纯函数）：命中任一屏蔽词（子串，不区分大小写）的弹幕不显示。
List<DanmakuItem> filterDanmaku(
  List<DanmakuItem> items,
  DanmakuSettings settings,
) {
  final words = settings.blockedWords
      .map((w) => w.trim().toLowerCase())
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty) return items;
  return items.where((it) {
    final text = it.text.toLowerCase();
    return !words.any(text.contains);
  }).toList();
}

/// 滚动弹幕轨道上限：基准 10 轨按密度缩放，同时不超过画面高度能容纳的轨数
///（每轨 28px），至少 1 轨。顶部/底部弹幕固定 3 轨，不受密度影响。
int danmakuMaxScrollLanes({
  required DanmakuDensity density,
  required double height,
}) {
  final byHeight = (height / 28).floor();
  final byDensity = (10 * density.scale).round();
  return byHeight.clamp(1, byDensity);
}

/// 弹幕字号：基准 17 按字号缩放。
double danmakuFontSize(DanmakuSettings settings) => 17 * settings.fontSizeScale;

/// 浮层：跟随播放进度（由外部 position 流驱动），滚动弹幕 9 秒横穿，
/// 顶部/底部弹幕停留 4 秒。轨道数按高度自动（每轨 28px，上限 10 轨）。
class DanmakuOverlay extends StatefulWidget {
  final List<DanmakuItem> items;
  final Stream<Duration> positionStream;
  final bool enabled;

  /// 弹幕设置：密度、字号、屏蔽词。null 时用默认设置（中密度、标准字号）。
  final DanmakuSettings? settings;

  const DanmakuOverlay({
    super.key,
    required this.items,
    required this.positionStream,
    this.enabled = true,
    this.settings,
  });

  @override
  State<DanmakuOverlay> createState() => _DanmakuOverlayState();
}

class _Active {
  final DanmakuItem item;
  final int lane;
  final DateTime shownAt;
  _Active(this.item, this.lane, this.shownAt);
}

class _DanmakuOverlayState extends State<DanmakuOverlay> {
  StreamSubscription<Duration>? _sub;
  double _posSec = 0;
  double _lastPosSec = 0;
  int _nextIdx = 0;
  final List<_Active> _active = [];
  Timer? _ticker;
  // 过滤后的在播列表（屏蔽词过滤后）；高度是最近一次布局的高度，
  // 密度轨道数按它算。
  List<DanmakuItem> _visibleItems = const [];
  double _viewHeight = 400;

  DanmakuSettings get _settings => widget.settings ?? _kDefaultSettings;

  static final _kDefaultSettings = DanmakuSettings();

  List<DanmakuItem> _filtered() =>
      filterDanmaku(widget.items, _settings);

  @override
  void initState() {
    super.initState();
    _visibleItems = _filtered();
    _sub = widget.positionStream.listen((pos) {
      final sec = pos.inMilliseconds / 1000.0;
      // 进度跳变（seek / 切集）超过 2.5 秒：重置发射指针与在屏弹幕，
      // 否则后退后弹幕不再出现、前进后旧弹幕扎堆。
      if ((sec - _lastPosSec).abs() > 2.5) {
        _active.clear();
        _nextIdx = _visibleItems.indexWhere((e) => e.timeSec > sec);
        if (_nextIdx < 0) _nextIdx = _visibleItems.length;
      }
      _lastPosSec = sec;
      _posSec = sec;
    });
    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) => _tick());
  }

  @override
  void didUpdateWidget(DanmakuOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.items, widget.items) ||
        !identical(oldWidget.settings, widget.settings)) {
      _visibleItems = _filtered();
      _active.clear();
      _nextIdx = 0;
      _lastPosSec = 0;
      _posSec = 0;
    }
  }

  void _tick() {
    if (!mounted || !widget.enabled) return;
    var changed = false;
    // 发射到时弹幕
    while (_nextIdx < _visibleItems.length &&
        _visibleItems[_nextIdx].timeSec <= _posSec) {
      final item = _visibleItems[_nextIdx++];
      if (item.isScroll || item.isTop || item.isBottom) {
        final laneCount = item.isScroll
            ? danmakuMaxScrollLanes(
                density: _settings.density,
                height: _viewHeight,
              )
            : 3;
        final lane = math.Random(item.timeSec.hashCode + _nextIdx)
            .nextInt(laneCount);
        _active.add(_Active(item, lane, DateTime.now()));
        changed = true;
      }
    }
    // 清理过期
    final before = _active.length;
    _active.removeWhere((a) {
      final life = a.item.isScroll ? 9.0 : 4.0;
      return DateTime.now().difference(a.shownAt).inMilliseconds / 1000.0 > life;
    });
    if (_active.length != before) changed = true;
    if (changed || _active.isNotEmpty) setState(() {});
  }

  @override
  void dispose() {
    _sub?.cancel();
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || _active.isEmpty) {
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          // 记下当前高度供 _tick 按密度算轨道上限（只记字段，不触发重建）。
          _viewHeight = constraints.maxHeight;
          final now = DateTime.now();
          return Stack(
            children: [
              for (final a in _active)
                if (a.item.isScroll)
                  Positioned(
                    top: 8 + a.lane * 28.0,
                    left: _scrollLeft(a, now, w),
                    child: _text(a.item),
                  )
                else
                  Positioned(
                    top: a.item.isTop ? 8 + a.lane * 28.0 : null,
                    bottom: a.item.isBottom ? 48 + a.lane * 28.0 : null,
                    left: 0,
                    right: 0,
                    child: Center(child: _text(a.item)),
                  ),
            ],
          );
        },
      ),
    );
  }

  double _scrollLeft(_Active a, DateTime now, double width) {
    final t = now.difference(a.shownAt).inMilliseconds / 9000.0;
    // 从右边缘外入场，匀速移到左边缘外
    return width - t * (width + 320);
  }

  Widget _text(DanmakuItem item) {
    return Text(
      item.text,
      maxLines: 1,
      overflow: TextOverflow.visible,
      style: TextStyle(
        color: item.color,
        fontSize: danmakuFontSize(_settings),
        shadows: const [
          Shadow(color: Colors.black, blurRadius: 2, offset: Offset(1, 1)),
        ],
      ),
    );
  }
}
