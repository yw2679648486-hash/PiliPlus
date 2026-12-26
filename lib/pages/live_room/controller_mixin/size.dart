part of 'package:PiliPlus/pages/live_room/controller.dart';

mixin _LiveSizeMixin on GetxController, _LiveDataMixin {
  StreamSubscription? _sizeSub;
  StreamSubscription? _playerSub;

  void _onSizeChanged((int, int) value) {
    final isVertical = value.$2 > value.$1;
    this.isVertical.value = isVertical;
    plPlayerController.isVertical = isVertical;
  }

  void _startSizeSub() {
    if (isVertical.value) return;
    _stopSizeSub();
    _sizeSub = plPlayerController.videoPlayerController?.stream.size.listen(
      _onSizeChanged,
    );
    _playerSub = plPlayerController.playerChanges.listen(
      (_) => _startSizeSub(),
    );
  }

  void _stopSizeSub() {
    _sizeSub?.cancel();
    _sizeSub = null;
    _playerSub?.cancel();
    _playerSub = null;
  }

  @override
  void onClose() {
    _stopSizeSub();
    super.onClose();
  }
}
