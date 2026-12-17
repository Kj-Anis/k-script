/// The lifecycle of one run, as the dashboard shows it.
library;

enum RunStatus {
  idle('Idle'),
  preparing('Preparing'),
  running('Running'),
  stopping('Stopping'),
  done('Finished'),
  stopped('Stopped'),
  failed('Failed');

  const RunStatus(this.label);

  final String label;

  bool get isBusy =>
      this == preparing || this == running || this == stopping;
}
