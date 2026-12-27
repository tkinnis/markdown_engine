import 'dart:math' as math;

/// How many times longer the large input of [measureGrowth] is than the small
/// one.
const int growthFactor = 16;

/// The growth above which work is taken to grow with the square of its input:
/// two and a half times that of linear work, and under a sixth of that of
/// quadratic work.
const double growthBound = 2.5;

/// What one unit of [large], the work of [small] on an input [growthFactor]
/// times as long, costs in units of [small]: 1 for linear work and
/// [growthFactor] for quadratic work.
///
/// Each round times [growthFactor] runs of [small] and then one of [large], so
/// linear work takes the two samples the same time and allocates as much in
/// both. What another process or the garbage collector takes from one it takes
/// from the other, whatever the machine's load. It can only make a sample
/// slower, so the fastest of each kind is compared. While the growth is at
/// [growthBound] more rounds are taken, up to a fixed count or time, and
/// quadratic work stays above it in every one of them.
double measureGrowth({
  required void Function() small,
  required void Function() large,
}) {
  const int minRounds = 10;
  const int maxRounds = 40;
  const Duration limit = Duration(seconds: 10);

  int timed(void Function() work, int times) {
    final Stopwatch watch = Stopwatch()..start();
    for (int i = 0; i < times; i++) {
      work();
    }
    return watch.elapsedMicroseconds;
  }

  // The first runs include compiling the code they reach.
  timed(small, growthFactor);
  timed(large, 1);

  final Stopwatch total = Stopwatch()..start();
  int bestSmall = timed(small, growthFactor);
  int bestLarge = timed(large, 1);
  for (
    int round = 1;
    round < maxRounds &&
        total.elapsed < limit &&
        (round < minRounds || bestLarge >= growthBound * bestSmall);
    round++
  ) {
    bestSmall = math.min(bestSmall, timed(small, growthFactor));
    bestLarge = math.min(bestLarge, timed(large, 1));
  }
  return bestLarge / bestSmall;
}
