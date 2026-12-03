import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/pages/local/local_history_controller.dart';
import 'package:kazumi/pages/local/local_page.dart';
import 'package:kazumi/services/local/local_media_picker_service.dart';

final localModule = createModule(
  path: '/local',
  register: (c) {
    c.route(
      '/',
      child: (context, state) => LocalPage(
        historyController: inject<LocalHistoryController>(),
        pickerService: inject<LocalMediaPickerService>(),
      ),
    );
  },
);
