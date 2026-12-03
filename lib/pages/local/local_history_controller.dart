import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_modular/flutter_modular.dart';
import 'package:kazumi/modules/local/local_history_item.dart';
import 'package:kazumi/repositories/local_history_repository.dart';

class LocalHistoryController extends ChangeNotifier implements Disposable {
  LocalHistoryController(this._repository) {
    _items = _repository.getAll();
    _changesSubscription = _repository.changes.listen((_) {
      _syncFromRepository();
    });
  }

  final ILocalHistoryRepository _repository;
  late List<LocalHistoryItem> _items;
  StreamSubscription<void>? _changesSubscription;
  bool _disposed = false;

  List<LocalHistoryItem> get items => List.unmodifiable(_items);

  void refresh() {
    if (_disposed) return;
    _items = _repository.getAll();
    notifyListeners();
  }

  LocalHistoryItem? findBySource(String uri, {String? filePath}) {
    return _repository.findBySource(uri, filePath: filePath);
  }

  Future<void> recordPlayback({
    required String uri,
    required String title,
    String? filePath,
    bool isContentUri = false,
    required Duration position,
    Duration duration = Duration.zero,
    String? lastSubtitlePath,
    bool updateSubtitlePath = false,
  }) async {
    await _repository.recordPlayback(
      uri: uri,
      title: title,
      filePath: filePath,
      isContentUri: isContentUri,
      position: position,
      duration: duration,
      lastSubtitlePath: lastSubtitlePath,
      updateSubtitlePath: updateSubtitlePath,
    );
    _syncFromRepository();
  }

  Future<void> updateLastSubtitle({
    required String uri,
    String? filePath,
    required String? subtitlePath,
  }) async {
    await _repository.updateLastSubtitle(
      uri: uri,
      filePath: filePath,
      subtitlePath: subtitlePath,
    );
    _syncFromRepository();
  }

  Future<void> deleteItem(String id) async {
    await _repository.deleteById(id);
    _syncFromRepository();
  }

  Future<void> clearAll() async {
    await _repository.clearAll();
    _syncFromRepository();
  }

  void _syncFromRepository() {
    if (_disposed) return;
    final next = _repository.getAll();
    if (!listEquals(_items, next)) {
      _items = next;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _changesSubscription?.cancel();
    _changesSubscription = null;
    super.dispose();
  }
}
