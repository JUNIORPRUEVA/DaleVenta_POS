import 'dart:convert';
import 'dart:io';
import 'package:daleventa_pos/core/app_update/app_update_models.dart';
import 'package:daleventa_pos/core/app_update/app_update_persistence.dart';
import 'package:daleventa_pos/core/app_update/app_update_persistence_store_io.dart';
import 'package:daleventa_pos/core/app_update/app_update_persistence_store.dart' as shared;
import 'package:flutter_test/flutter_test.dart';

// Exercise the actual IO store through the same conditional store contract as
// persistence, including when the analyzer selects the web stub declaration.
class _PersistedFiles extends shared.UpdateStateFileStore {
  const _PersistedFiles(this.files);
  final UpdateStateFileStore files;
  @override
  Future<Map<String,dynamic>?> readJson() => files.readJson();
  @override
  Future<void> writeJson(Map<String,dynamic> json) => files.writeJson(json);
}

void main() {
  test('a transient Windows sharing violation recovers without losing state', () async {
    final root = await Directory.systemTemp.createTemp('fullpos-updater-lock-');
    addTearDown(() => root.delete(recursive:true));
    var calls = 0;
    final store = UpdateStateFileStore(rootDirectory: root, delay: (_) async {},
      renameFile: (source, target) async {
        if (++calls == 1) throw const FileSystemException('synthetic locked file', '', OSError('sharing',32));
        await source.rename(target);
      });
    final persistence = UpdatePersistence(_PersistedFiles(store));
    final state = PersistedUpdateState.initial();
    expect(await persistence.saveAndConfirm(state), isTrue);
    expect(calls, 2);
    expect(await store.readJson(), state.toJson());
  });

  for (final code in [5,32]) {
    test('permanent OS $code preserves old state and cannot falsely confirm a temp write', () async {
      final root = await Directory.systemTemp.createTemp('fullpos-updater-denied-');
      addTearDown(() => root.delete(recursive:true));
      final old = PersistedUpdateState.initial();
      await UpdateStateFileStore(rootDirectory: root).writeJson(old.toJson());
      var calls = 0;
      final store = UpdateStateFileStore(rootDirectory: root, delay: (_) async {},
        renameFile: (_, _) async { calls++; throw FileSystemException('synthetic denied','',OSError('denied',code)); });
      final newer = old.copyWith(lastUpdateResult:'READY_TO_INSTALL');
      expect(await UpdatePersistence(_PersistedFiles(store)).saveAndConfirm(newer), isFalse);
      expect(calls, 3);
      final original = jsonDecode(await File('${root.path}/update_state.json').readAsString());
      expect(original, old.toJson());
    });
  }
}
