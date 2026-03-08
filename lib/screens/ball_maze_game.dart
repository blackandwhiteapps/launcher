import 'dart:async';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:sensors_plus/sensors_plus.dart';

class BallMazeGame extends StatefulWidget {
  const BallMazeGame({super.key});

  @override
  State<BallMazeGame> createState() => _BallMazeGameState();
}

class _BallMazeGameState extends State<BallMazeGame>
    with SingleTickerProviderStateMixin {
  static const double _ballRadius = 12.0;
  static const double _holeRadius = 19.0;
  static const double _boardPad = 44.0;
  static const double _gravityScale = 260.0;

  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;

  Offset _ballPos = Offset.zero;
  Offset _ballVel = Offset.zero;
  Offset _accel = Offset.zero;

  int _level = 1;
  bool _gameStarted = false;
  bool _transitioning = false;
  bool _boardInitialized = false;
  bool _wonLast = false; // flash color: white = win, dim = fail

  late Rect _board;
  List<_Seg> _walls = [];
  Offset _holePos = Offset.zero;

  StreamSubscription<AccelerometerEvent>? _accelSub;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick)..start();
    try {
      _accelSub = accelerometerEventStream().listen(
        (e) => _accel = Offset(e.x, -e.y),
        onError: (_) {},
      );
    } catch (_) {
      // Device has no accelerometer — game still playable via gravity default
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _accelSub?.cancel();
    super.dispose();
  }

  void _initBoard(Size size) {
    _board = Rect.fromLTWH(
      _boardPad,
      _boardPad,
      size.width - _boardPad * 2,
      size.height - _boardPad * 2,
    );
    _boardInitialized = true;
    _generateCourse(_level);
  }

  void _generateCourse(int level) {
    final rng = Random(level * 13337 + 7);
    final walls = <_Seg>[];

    // Horizontal barrier rows — one more per level (capped at 5)
    final rowCount = min(level, 5);
    final rowSpacing = _board.height / (rowCount + 1);
    final gapW = max(90.0 - level * 7.0, 46.0);

    for (int r = 1; r <= rowCount; r++) {
      final y = _board.top + rowSpacing * r;
      final maxStart = _board.width - gapW;
      final gapStart = _board.left + rng.nextDouble() * maxStart;
      final gapEnd = gapStart + gapW;

      if (gapStart > _board.left + 6) {
        walls.add(_Seg(Offset(_board.left, y), Offset(gapStart, y)));
      }
      if (gapEnd < _board.right - 6) {
        walls.add(_Seg(Offset(gapEnd, y), Offset(_board.right, y)));
      }
    }

    // Vertical stubs added from level 3 onward
    if (level >= 3) {
      final vCount = min(level - 2, 4);
      for (int i = 0; i < vCount; i++) {
        final x = _board.left + _board.width * (0.15 + rng.nextDouble() * 0.7);
        final topY =
            _board.top + _board.height * (0.08 + rng.nextDouble() * 0.35);
        final h = 32.0 + rng.nextDouble() * 52.0;
        walls.add(_Seg(Offset(x, topY), Offset(x, topY + h)));
      }
    }

    // Hole in the lower quarter of the board
    final hx =
        _board.left + _board.width * (0.15 + rng.nextDouble() * 0.70);
    final hy = _board.top + _board.height * (0.76 + rng.nextDouble() * 0.10);

    _walls = walls;
    _holePos = Offset(hx, hy);
    _ballPos = Offset(_board.center.dx, _board.top + _ballRadius + 18.0);
    _ballVel = Offset.zero;
    _lastTick = Duration.zero;
  }

  void _tick(Duration elapsed) {
    // Always keep lastTick current so dt is sane after a pause/transition
    final dt = _lastTick == Duration.zero
        ? 0.0
        : (elapsed - _lastTick).inMicroseconds / 1e6;
    _lastTick = elapsed;

    if (!_gameStarted || _transitioning || !_boardInitialized) return;

    _stepPhysics(dt.clamp(0.001, 0.05));
  }

  void _stepPhysics(double dt) {
    // Gravity from accelerometer tilt
    _ballVel += _accel * _gravityScale * dt;

    // Speed cap
    final spd = _ballVel.distance;
    if (spd > 650) _ballVel = _ballVel / spd * 650;

    // Exponential damping (frame-rate independent)
    _ballVel = _ballVel * exp(-1.6 * dt);

    // Move
    _ballPos = _ballPos + _ballVel * dt;

    // Resolve wall collisions (two passes for stability)
    for (int pass = 0; pass < 2; pass++) {
      for (final w in _walls) {
        _resolveWall(w);
      }
    }

    // Hole check: success when ball center overlaps the inner hole area
    if ((_ballPos - _holePos).distance < _holeRadius * 0.65) {
      _win();
      return;
    }

    // Out-of-bounds: fell off the board edge
    const oob = 48.0;
    if (_ballPos.dx < _board.left - oob ||
        _ballPos.dx > _board.right + oob ||
        _ballPos.dy < _board.top - oob ||
        _ballPos.dy > _board.bottom + oob) {
      _fail();
      return;
    }

    setState(() {});
  }

  void _resolveWall(_Seg w) {
    final cp = _closestPointOnSeg(_ballPos, w.a, w.b);
    final delta = _ballPos - cp;
    final dist = delta.distance;
    if (dist < _ballRadius && dist > 0.001) {
      final n = delta / dist;
      _ballPos = cp + n * (_ballRadius + 0.5);
      final vDotN = _ballVel.dx * n.dx + _ballVel.dy * n.dy;
      if (vDotN < 0) {
        const restitution = 0.30;
        _ballVel = Offset(
          _ballVel.dx - n.dx * vDotN * (1 + restitution),
          _ballVel.dy - n.dy * vDotN * (1 + restitution),
        );
      }
    }
  }

  Offset _closestPointOnSeg(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final lenSq = ab.dx * ab.dx + ab.dy * ab.dy;
    if (lenSq < 0.001) return a;
    final t =
        ((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / lenSq;
    final tc = t.clamp(0.0, 1.0);
    return Offset(a.dx + ab.dx * tc, a.dy + ab.dy * tc);
  }

  void _win() {
    _wonLast = true;
    _transitioning = true;
    setState(() {});
    Future.delayed(const Duration(milliseconds: 520), () {
      if (!mounted) return;
      _level++;
      _generateCourse(_level);
      setState(() => _transitioning = false);
    });
  }

  void _fail() {
    _wonLast = false;
    _transitioning = true;
    setState(() {});
    Future.delayed(const Duration(milliseconds: 380), () {
      if (!mounted) return;
      _generateCourse(_level);
      setState(() => _transitioning = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.of(context).padding.top;

    return Scaffold(
      backgroundColor: Colors.black,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);

          if (!_boardInitialized) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() => _initBoard(size));
            });
          }

          return Stack(
            children: [
              // ── Game canvas ──────────────────────────────────────────
              GestureDetector(
                onTap: (!_gameStarted && _boardInitialized)
                    ? () => setState(() => _gameStarted = true)
                    : null,
                child: _boardInitialized
                    ? CustomPaint(
                        size: size,
                        painter: _MazePainter(
                          board: _board,
                          walls: _walls,
                          holePos: _holePos,
                          holeRadius: _holeRadius,
                          ballPos: _ballPos,
                          ballRadius: _ballRadius,
                          gameStarted: _gameStarted,
                        ),
                      )
                    : const SizedBox.expand(),
              ),

              // ── Transition flash ─────────────────────────────────────
              if (_transitioning)
                Positioned.fill(
                  child: Container(
                    color: _wonLast
                        ? Colors.white.withOpacity(0.18)
                        : Colors.white.withOpacity(0.06),
                  ),
                ),

              // ── Level label ──────────────────────────────────────────
              if (_boardInitialized)
                Positioned(
                  top: topPad + 10,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Text(
                      'LEVEL $_level',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        letterSpacing: 5,
                        fontWeight: FontWeight.w300,
                      ),
                    ),
                  ),
                ),

              // ── Tap-to-start overlay ─────────────────────────────────
              if (!_gameStarted && _boardInitialized)
                Positioned.fill(
                  child: GestureDetector(
                    onTap: () => setState(() => _gameStarted = true),
                    child: Container(
                      color: Colors.transparent,
                      alignment: Alignment.center,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'B A L L',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 28,
                              letterSpacing: 10,
                              fontWeight: FontWeight.w100,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            'tilt to roll · reach the hole',
                            style: TextStyle(
                              color: Colors.white.withOpacity(0.30),
                              fontSize: 11,
                              letterSpacing: 2.5,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'tap to begin',
                            style: TextStyle(
                              color: Colors.white.withOpacity(0.22),
                              fontSize: 11,
                              letterSpacing: 2.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),

              // ── Close button ─────────────────────────────────────────
              Positioned(
                top: topPad + 4,
                right: 14,
                child: GestureDetector(
                  onTap: () => Navigator.of(context).pop(),
                  child: const Padding(
                    padding: EdgeInsets.all(10),
                    child: Text(
                      '×',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 26,
                        fontWeight: FontWeight.w200,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ── Data models ─────────────────────────────────────────────────────────────

class _Seg {
  final Offset a, b;
  const _Seg(this.a, this.b);
}

// ── Painter ──────────────────────────────────────────────────────────────────

class _MazePainter extends CustomPainter {
  final Rect board;
  final List<_Seg> walls;
  final Offset holePos;
  final double holeRadius;
  final Offset ballPos;
  final double ballRadius;
  final bool gameStarted;

  const _MazePainter({
    required this.board,
    required this.walls,
    required this.holePos,
    required this.holeRadius,
    required this.ballPos,
    required this.ballRadius,
    required this.gameStarted,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;

    // Board outline
    canvas.drawRect(board, line);

    // Internal walls
    for (final w in walls) {
      canvas.drawLine(w.a, w.b, line);
    }

    // Hole: black fill + white ring + faint inner ring
    canvas.drawCircle(
      holePos,
      holeRadius,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.fill,
    );
    canvas.drawCircle(holePos, holeRadius, line);
    canvas.drawCircle(
      holePos,
      holeRadius * 0.52,
      Paint()
        ..color = Colors.white.withOpacity(0.25)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );

    // Ball
    if (!gameStarted) return;

    // White body
    canvas.drawCircle(
      ballPos,
      ballRadius,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill,
    );

    // Black glimmer spot — offset upper-left to fake a light source
    canvas.drawCircle(
      ballPos + Offset(-ballRadius * 0.27, -ballRadius * 0.27),
      ballRadius * 0.34,
      Paint()
        ..color = Colors.black.withOpacity(0.72)
        ..style = PaintingStyle.fill,
    );
  }

  @override
  bool shouldRepaint(_MazePainter old) => true;
}
