/// Values shared by the whole application. They mirror `cli/codespaces_cli.py`
/// so the desktop app behaves exactly like the command line tool.
library;

const String appName = 'KM Codespaces';
const String appVersion = '2027-01-01.1';

/// The build of the Python CLI this app reproduces.
const String cliCompatibility = '2026-12-16.2';

const String apiBase = 'https://api.github.com';
const String userAgent = 'km-app/1.0';
const String defaultUserAgent = userAgent;

const String defaultRepo = 'github/codespaces-jupyter';
const String defaultWorker = 'codespaces';
const int defaultPort = 6080;
const int defaultAccountLimit = 200;
const String defaultContainer = 'debian_gui';
const String defaultClone = 'https://github.com/Kj-Anis/psm2.git';
const String defaultDeploy = 'CPU_PERCENT=75 WORKER={worker} bash deploy-kryptex.sh';

/// The exact compose file the CLI writes into every codespace.
const String composeText = 'services:\n'
    '  debian-desktop:\n'
    '    image: lscr.io/linuxserver/webtop:debian-xfce\n'
    '    container_name: debian_gui\n'
    '    privileged: true\n'
    '    ports:\n'
    "      - '6080:3000'\n";

const String ghMissingMessage =
    'the `gh` CLI was not found; it is needed for `gh codespace ssh` and the '
    'forwarded port.\n'
    'install it: winget install --id GitHub.cli -e\n'
    'or point at it in Settings (the GH_BIN variable works too)';

const String portableGhDir = r'G:\win-apps\Github-Cli';

const int tokenMaskChars = 12;
const int logBufferSize = 4000;
