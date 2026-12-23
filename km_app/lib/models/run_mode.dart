/// What the Run button is asked to do.
library;

enum RunMode {
  deploy(
    'Deploy & recycle',
    'Deploy every eligible account with an independent shutdown timer for each codespace.',
    needsGh: true,
  ),
  refresh(
    'Refresh',
    'Deploy the codespaces GitHub stopped early and leave running ones alone.',
    needsGh: true,
  ),
  stopOnly(
    'Stop codespaces',
    'Stop the selected codespaces now, without deploying anything.',
  ),
  quotaScan(
    'Quota scan',
    'Read each account\'s codespaces and the saved quota, without changing it.',
  ),
  listCodespaces(
    'List codespaces',
    'Fetch the codespaces of every account for inspection.',
  );

  const RunMode(this.label, this.description, {this.needsGh = false});

  final String label;
  final String description;

  /// `gh` is required for ssh and forwarded ports.
  final bool needsGh;

  bool get usesPipeline => this == deploy || this == refresh;
}
