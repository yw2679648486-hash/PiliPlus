import 'dart:math' as math;

import 'package:PiliPlus/plugin/system_player/system_player.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

/// The bars above and below the picture. What is between them is left to the
/// widget behind.
class SystemPlayerControls extends StatefulWidget {
  const SystemPlayerControls({
    super.key,
    required this.title,
    required this.state,
    required this.position,
    required this.rate,
    required this.isInfoShown,
    required this.onBack,
    required this.onPlayOrPause,
    required this.onSeek,
    required this.onDragging,
    required this.onRate,
    required this.onPip,
    required this.onInfo,
    required this.onRotate,
  });

  final String title;
  final ValueListenable<SystemPlayerState> state;
  final ValueListenable<Duration> position;
  final double rate;
  final bool isInfoShown;
  final VoidCallback onBack;
  final VoidCallback onPlayOrPause;
  final ValueChanged<Duration> onSeek;

  /// Whether the progress bar is held.
  final ValueChanged<bool> onDragging;
  final ValueChanged<double> onRate;
  final VoidCallback onPip;
  final VoidCallback onInfo;
  final VoidCallback onRotate;

  @override
  State<SystemPlayerControls> createState() => _SystemPlayerControlsState();
}

class _SystemPlayerControlsState extends State<SystemPlayerControls> {
  /// Where the progress bar is held, in milliseconds.
  double? _dragging;

  // Each bar is only as high as it has to be in a column. Aligned in a stack,
  // the progress bar would take the whole height.
  @override
  Widget build(BuildContext context) => Column(
    mainAxisAlignment: .spaceBetween,
    children: [_buildTop(), _buildBottom(context)],
  );

  Widget _buildTop() => ColoredBox(
    color: Colors.black38,
    child: SafeArea(
      bottom: false,
      child: Row(
        children: [
          IconButton(
            tooltip: '返回',
            onPressed: widget.onBack,
            icon: const Icon(Icons.arrow_back, color: Colors.white),
          ),
          Expanded(
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: .ellipsis,
              style: const TextStyle(color: Colors.white),
            ),
          ),
          PopupMenuButton<double>(
            tooltip: '倍速',
            initialValue: widget.rate,
            onSelected: widget.onRate,
            itemBuilder: (_) => [
              for (final rate in const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
                PopupMenuItem(value: rate, child: Text('${rate}x')),
            ],
            child: Padding(
              padding: const .all(12),
              child: Text(
                '${widget.rate}x',
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ),
          IconButton(
            tooltip: '画中画',
            onPressed: widget.onPip,
            icon: const Icon(Icons.picture_in_picture_alt, color: Colors.white),
          ),
          IconButton(
            tooltip: '播放数据',
            onPressed: widget.onInfo,
            icon: Icon(
              widget.isInfoShown ? Icons.info : Icons.info_outline,
              color: Colors.white,
            ),
          ),
        ],
      ),
    ),
  );

  Widget _buildBottom(BuildContext context) {
    final isLandscape = MediaQuery.orientationOf(context) == .landscape;
    return ColoredBox(
      color: Colors.black38,
      child: SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: Listenable.merge([widget.position, widget.state]),
          builder: (_, _) {
            final state = widget.state.value;
            final total = state.duration.inMilliseconds.toDouble();
            final position = math.min(
              _dragging ?? widget.position.value.inMilliseconds.toDouble(),
              total,
            );
            String format(double ms) => DurationUtils.formatDuration(
              ms ~/ Duration.millisecondsPerSecond,
            );
            return Row(
              children: [
                IconButton(
                  tooltip: state.isPlaying ? '暂停' : '播放',
                  onPressed: widget.onPlayOrPause,
                  icon: Icon(
                    state.isPlaying ? Icons.pause : Icons.play_arrow,
                    color: Colors.white,
                  ),
                ),
                Text(
                  '${format(position)} / ${format(total)}',
                  style: const TextStyle(fontSize: 12, color: Colors.white),
                ),
                Expanded(
                  child: Slider(
                    max: math.max(total, 1),
                    value: position,
                    onChanged: total == 0
                        ? null
                        : (value) {
                            if (_dragging == null) widget.onDragging(true);
                            setState(() => _dragging = value);
                          },
                    onChangeEnd: (value) {
                      setState(() => _dragging = null);
                      widget
                        ..onSeek(Duration(milliseconds: value.round()))
                        ..onDragging(false);
                    },
                  ),
                ),
                IconButton(
                  tooltip: isLandscape ? '竖屏' : '横屏',
                  onPressed: widget.onRotate,
                  icon: Icon(
                    isLandscape ? Icons.fullscreen_exit : Icons.fullscreen,
                    color: Colors.white,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
