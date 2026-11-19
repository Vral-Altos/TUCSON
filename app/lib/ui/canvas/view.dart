import 'package:flutter/widgets.dart';
import 'package:ui_mesh/ui_mesh.dart' show TimeScale, VaTimeAxis, minPxPerHour, maxPxPerHour;

const double minScale = 0.12;
const double maxScale = 3;

/// The horizontal timescale's ruler height (the shared time axis's), kept
/// here so the view can frame below it.
abstract final class RulerHeight {
  static const value = VaTimeAxis.rulerHeight;
}

/// A canvas's viewport: screen = world × [scale] + [pan]. On the timescale
/// [scale] stays 1 and zoom changes [pxPerHour] instead (time stretches; text
/// does not). Listeners are told on every change; [timeEpoch] moves only when
/// [pxPerHour] does, because that changes the layout.
///
/// A [vertical] timescale runs time down the screen: world y is time, world x
/// is the screen's x (it does not pan sideways).
class CanvasView extends ChangeNotifier {
  CanvasView({required this.timescale, bool vertical = false, Offset pan = Offset.zero, double scale = 1, double pxPerHour = 60})
    : _vertical = timescale && vertical,
      _pan = timescale && vertical ? Offset(0, pan.dy) : pan,
      _scale = timescale ? 1 : scale.clamp(minScale, maxScale),
      _pxPerHour = pxPerHour.clamp(minPxPerHour, maxPxPerHour);

  final bool timescale;
  bool _vertical;

  bool get vertical => _vertical;

  /// Turns the time axis, keeping the time at the centre of the screen there.
  void setVertical(bool v) {
    if (!timescale || v == _vertical) return;
    final centre = Offset(size.width / 2, size.height / 2);
    final t = timeAtScreen(centre);
    _vertical = v;
    final pos = time.xOf(t);
    _pan = v ? Offset(0, centre.dy - pos) : Offset(centre.dx - pos, RulerHeight.value + 20);
    _timeEpoch++;
    notifyListeners();
  }

  /// The world position of [t] along the time axis.
  double timePos(DateTime t) => time.xOf(t);

  /// The time under a world point.
  DateTime timeAtWorld(Offset world) => time.timeAt(_vertical ? world.dy : world.dx);

  DateTime timeAtScreen(Offset screen) => timeAtWorld(toWorld(screen));

  /// The screen position of [t] along the time axis (x, or y when vertical).
  double screenPosOf(DateTime t) => _vertical ? time.xOf(t) + _pan.dy : time.xOf(t) * _scale + _pan.dx;

  /// [world] moved along the time axis by [d] (screen pixels).
  double axisDelta(Offset worldDelta) => _vertical ? worldDelta.dy : worldDelta.dx;
  Offset _pan;
  double _scale;
  double _pxPerHour;
  int _timeEpoch = 0;
  Size size = Size.zero;

  Offset get pan => _pan;
  double get scale => _scale;
  double get pxPerHour => _pxPerHour;
  int get timeEpoch => _timeEpoch;
  TimeScale get time => TimeScale(_pxPerHour);

  Offset toScreen(Offset world) => world * _scale + _pan;
  Offset toWorld(Offset screen) => (screen - _pan) / _scale;
  Rect rectToScreen(Rect r) => Rect.fromPoints(toScreen(r.topLeft), toScreen(r.bottomRight));
  Rect get visibleWorld => Rect.fromPoints(toWorld(Offset.zero), toWorld(Offset(size.width, size.height)));

  Matrix4 get matrix => Matrix4.identity()
    ..translateByDouble(_pan.dx, _pan.dy, 0, 1)
    ..scaleByDouble(_scale, _scale, 1, 1);

  void panBy(Offset delta) {
    if (_vertical) delta = Offset(0, delta.dy);
    if (delta == Offset.zero) return;
    _pan += delta;
    notifyListeners();
  }

  void set({Offset? pan, double? scale, double? pxPerHour}) {
    if (pan != null) _pan = _vertical ? Offset(0, pan.dy) : pan;
    if (scale != null && !timescale) _scale = scale.clamp(minScale, maxScale);
    if (pxPerHour != null && pxPerHour != _pxPerHour) {
      _pxPerHour = pxPerHour.clamp(minPxPerHour, maxPxPerHour);
      _timeEpoch++;
    }
    notifyListeners();
  }

  /// Zooms by [factor] keeping the point under [focal] (screen) still: space
  /// on the Flow canvas, time on the timescale.
  void zoomAt(Offset focal, double factor) {
    if (timescale) {
      final next = (_pxPerHour * factor).clamp(minPxPerHour, maxPxPerHour);
      final ratio = next / _pxPerHour;
      if (ratio == 1) return;
      _pan = _vertical
          ? Offset(0, focal.dy - (focal.dy - _pan.dy) * ratio)
          : Offset(focal.dx - (focal.dx - _pan.dx) * ratio, _pan.dy);
      _pxPerHour = next;
      _timeEpoch++;
    } else {
      final next = (_scale * factor).clamp(minScale, maxScale);
      final world = toWorld(focal);
      _scale = next;
      _pan = focal - world * next;
    }
    notifyListeners();
  }

  /// The pan and scale that frame [world] with [margin] (screen px).
  ({Offset pan, double scale}) framing(Rect world, {double margin = 96}) {
    if (size.isEmpty) return (pan: _pan, scale: _scale);
    var s = _scale;
    if (!timescale) {
      final sx = (size.width - margin * 2) / (world.width <= 0 ? 1 : world.width);
      final sy = (size.height - margin * 2) / (world.height <= 0 ? 1 : world.height);
      s = (sx < sy ? sx : sy).clamp(minScale, 1.25);
    }
    final pan = Offset(size.width / 2, size.height / 2) - world.center * s;
    return (pan: _vertical ? Offset(0, pan.dy) : pan, scale: s);
  }
}
