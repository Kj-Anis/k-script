import 'package:flutter/material.dart';

import 'controllers/app_controller.dart';
import 'ui/app_scope.dart';
import 'ui/app_shell.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(AppScope(controller: AppController(), child: const KmApp()));
}
