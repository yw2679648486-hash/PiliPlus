import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:PiliPlus/common/widgets/dialog/dialog.dart';
import 'package:PiliPlus/services/play_stats/play_session.dart';
import 'package:PiliPlus/services/play_stats/play_stats.dart';
import 'package:PiliPlus/services/play_stats/play_summary.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/storage_utils.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// What [PlayStats] has collected.
class PlayStatsPage extends StatefulWidget {
  const PlayStatsPage({super.key});

  @override
  State<PlayStatsPage> createState() => _PlayStatsPageState();
}

class _PlayStatsPageState extends State<PlayStatsPage> {
  bool _isEnabled = Pref.enablePlayStats;
  List<Map<String, dynamic>>? _sessions;
  Map<PlayKind, PlaySummary> _kinds = const {};

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    final sessions = await PlayStats.instance.read();
    if (!mounted) return;
    setState(() {
      _sessions = sessions;
      _kinds = PlaySummary.byKind(sessions);
    });
  }

  String get _summary => [
    for (final MapEntry(:key, :value) in _kinds.entries)
      '【${key.label}】\n${value.describe().join('\n')}',
  ].join('\n\n');

  Future<void> _export() async {
    final info = await PackageInfo.fromPlatform();
    final text = [
      jsonEncode({
        'version': '${info.version}+${info.buildNumber}',
        'system': Platform.operatingSystemVersion,
        'exported': DateTime.now().toIso8601String().substring(0, 19),
      }),
      for (final e in _sessions!) jsonEncode(e),
    ].join('\n');
    await StorageUtils.saveBytes2File(
      name: 'piliplus_play_stats.txt',
      bytes: Uint8List.fromList(utf8.encode(text)),
    );
  }

  Future<void> _clear() async {
    if (!await showConfirmDialog(
      context: context,
      title: const Text('清空播放统计？'),
    )) {
      return;
    }
    await PlayStats.instance.clear();
    await _read();
  }

  @override
  Widget build(BuildContext context) {
    final sessions = _sessions;
    final hasData = sessions != null && sessions.isNotEmpty;
    final outline = ColorScheme.of(context).outline;
    return Scaffold(
      appBar: AppBar(
        title: const Text('播放统计'),
        actions: [
          IconButton(
            tooltip: '复制摘要',
            onPressed: hasData ? () => Utils.copyText(_summary) : null,
            icon: const Icon(Icons.copy, size: 20),
          ),
          IconButton(
            tooltip: '清空',
            onPressed: hasData ? _clear : null,
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
      body: ListView(
        padding: .only(bottom: MediaQuery.viewPaddingOf(context).bottom + 24),
        children: [
          SwitchListTile(
            title: const Text('记录播放统计'),
            subtitle: Text(
              '只存在本机，不含视频标题、编号、完整地址和账号',
              style: TextStyle(fontSize: 13, color: outline),
            ),
            value: _isEnabled,
            onChanged: (value) {
              setState(() => _isEnabled = value);
              GStorage.setting.put(SettingBoxKey.enablePlayStats, value);
            },
          ),
          ListTile(
            enabled: hasData,
            leading: const Icon(Icons.ios_share),
            title: const Text('导出详细数据'),
            subtitle: const Text('每次播放一行，发给开发者用于优化'),
            onTap: _export,
          ),
          if (sessions == null)
            const Padding(
              padding: .all(32),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (sessions.isEmpty)
            Padding(
              padding: const .all(32),
              child: Text(
                '还没有数据，播放几个视频后再来看',
                textAlign: .center,
                style: TextStyle(color: outline),
              ),
            )
          else
            for (final MapEntry(:key, :value) in _kinds.entries)
              Card(
                margin: const .fromLTRB(16, 12, 16, 0),
                child: Padding(
                  padding: const .all(16),
                  child: Column(
                    crossAxisAlignment: .start,
                    spacing: 4,
                    children: [
                      Text(
                        key.label,
                        style: const TextStyle(fontSize: 16, fontWeight: .bold),
                      ),
                      for (final line in value.describe())
                        Text(line, style: const TextStyle(fontSize: 13)),
                    ],
                  ),
                ),
              ),
        ],
      ),
    );
  }
}
