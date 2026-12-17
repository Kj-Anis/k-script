/// Tiny abstraction over `Future.delayed`, so tests never really wait.
library;

abstract class Sleeper {
  const Sleeper();

  Future<void> sleep(Duration duration);
}

class RealSleeper extends Sleeper {
  const RealSleeper();

  @override
  Future<void> sleep(Duration duration) => Future<void>.delayed(duration);
}
