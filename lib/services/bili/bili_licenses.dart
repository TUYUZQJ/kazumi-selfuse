import 'package:flutter/foundation.dart';

bool _biliLicensesRegistered = false;

/// 注册 B 站模块所参考的第三方开源项目与 MIT/GPL-3.0 许可声明，
/// 确保打包产物在「关于 → 开源许可证」中完整展示版权与许可文本。
void registerBiliThirdPartyLicenses() {
  if (_biliLicensesRegistered) return;
  _biliLicensesRegistered = true;
  LicenseRegistry.addLicense(() async* {
    yield const LicenseEntryWithLineBreaks(
      <String>['Project Nayuki QR-Code-generator (reference)'],
      '''Copyright (c) Project Nayuki. (MIT License)
https://github.com/nayuki/QR-Code-generator

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:
- The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.
- The Software is provided "as is", without warranty of any kind, express or
  implied, including but not limited to the warranties of merchantability,
  fitness for a particular purpose and noninfringement. In no event shall the
  authors or copyright holders be liable for any claim, damages or other
  liability, whether in an action of contract, tort or otherwise, arising from,
  out of or in connection with the Software or the use or other dealings in the
  Software.''',
    );
    yield const LicenseEntryWithLineBreaks(
      <String>['pilipala (reference)'],
      '''guozhigq/pilipala — Copyright (c) guozhigq
Licensed under the GNU General Public License v3.0 (GPL-3.0).
https://github.com/guozhigq/pilipala

Referenced for Dart WBI parameter encoding, DASH stream/CDN prioritization,
QR login cookie parsing, video playback/comments, history and dynamics.''',
    );
    yield const LicenseEntryWithLineBreaks(
      <String>['BiliSail (reference)'],
      '''CKopoer/BiliSail — Copyright (c) CKopoer
Licensed under the GNU General Public License v3.0 (GPL-3.0).
https://github.com/CKopoer/BiliSail

Referenced for layered Bilibili service architecture, DASH dual-track playback
adaptation, QR login, watch history and watch-later behavior.''',
    );
    yield const LicenseEntryWithLineBreaks(
      <String>['bilibili-API-collect (documentation reference)'],
      '''SocialSisterYi/bilibili-API-collect
https://github.com/SocialSisterYi/bilibili-API-collect

Community documentation referenced for WBI signing, QR login, playurl DASH,
live streaming & message stream binary protocol, comments cursor pagination,
XML danmaku endpoints, watch history, watch later and dynamics.
https://github.com/bilibili-plugins/bilibili-api-collect''',
    );
  });
}
