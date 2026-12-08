import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/pages/bili/bili_home_page.dart';

final biliModule = createModule(
  path: '/bili',
  register: (c) {
    c.route(
      '/',
      transition: TransitionType.none,
      child: (context, state) => const BiliHomePage(),
    );
  },
);
