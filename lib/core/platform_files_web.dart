import 'dart:async';
import 'dart:convert';
import 'dart:io' show FileSystemException, OSError;
import 'dart:js_interop';

import 'package:web/web.dart' as web;

export 'dart:io' show FileSystemException, OSError;

// Only native app-private JSON files use this browser backend. Received files
// use an explicit browser download and are never persisted through this cache.
abstract final class BrowserPrivateFiles {
  static web.IDBDatabase? _database;
  static final _files = <String, String>{};
  static final _versions = <String, int>{};

  static Future<void> initialize() async {
    _database?.close();
    _files.clear();
    _versions.clear();
    final request = web.window.indexedDB.open('lanbird-native-vault-v1', 1);
    request.onupgradeneeded = ((web.Event _) {
      final db = request.result as web.IDBDatabase;
      db.createObjectStore('files');
    }).toJS;
    _database = await _result(request) as web.IDBDatabase;
    try {
      await _adoptLegacy(_database!);
    } on Object {
      // 옛 데이터를 못 옮겨도 새 저장소는 그대로 씀
    }
    final store = _database!.transaction('files'.toJS).objectStore('files');
    final keyRequest = _result(store.getAllKeys());
    final valueRequest = _result(store.getAll());
    final keys = await keyRequest as JSArray<JSAny?>;
    final values = await valueRequest as JSArray<JSAny?>;
    for (var i = 0; i < keys.length; i++) {
      final path = (keys[i] as JSString).toDart;
      final record = jsonDecode((values[i] as JSString).toDart) as Map;
      if (record['data'] != null) _files[path] = record['data'] as String;
      _versions[path] = record['revision'] as int;
    }
  }

  // 1.0.3까지 앱 이름이 Intragram이라 DB와 경로 앞부분도 그 이름이었음. 옛 DB가 남아 있으면
  // 새 DB에 없는 파일만 옮기고 옛 DB는 지움 (다른 탭이 열고 있으면 그 탭이 닫힐 때 지워짐)
  static const _legacyDatabase = 'intragram-native-vault-v1';
  static const _legacyPrefix = 'intragram-private/';

  static Future<void> _adoptLegacy(web.IDBDatabase db) async {
    final factory = web.window.indexedDB;
    final known = (await factory.databases().toDart).toDart;
    if (!known.any((info) => info.name == _legacyDatabase)) return;
    final legacy =
        await _result(factory.open(_legacyDatabase, 1)) as web.IDBDatabase;
    final JSArray<JSAny?> keys;
    final JSArray<JSAny?> values;
    try {
      if (!legacy.objectStoreNames.contains('files')) return;
      final store = legacy.transaction('files'.toJS).objectStore('files');
      final keyRequest = _result(store.getAllKeys());
      final valueRequest = _result(store.getAll());
      keys = await keyRequest as JSArray<JSAny?>;
      values = await valueRequest as JSArray<JSAny?>;
    } finally {
      legacy.close();
    }
    final tx = db.transaction('files'.toJS, 'readwrite');
    final done = Completer<void>();
    tx.oncomplete = ((web.Event _) => done.complete()).toJS;
    tx.onabort = ((web.Event _) => done.completeError(
      const FileSystemException('Browser storage migration failed'),
    )).toJS;
    final store = tx.objectStore('files');
    final existing = store.getAllKeys();
    existing.onsuccess = ((web.Event _) {
      final present = {
        for (final key in (existing.result as JSArray<JSAny?>).toDart)
          (key as JSString).toDart,
      };
      for (var i = 0; i < keys.length; i++) {
        final old = (keys[i] as JSString).toDart;
        final path = old.startsWith(_legacyPrefix)
            ? 'lanbird-private/${old.substring(_legacyPrefix.length)}'
            : old;
        if (!present.contains(path)) store.put(values[i], path.toJS);
      }
    }).toJS;
    await done.future;
    factory.deleteDatabase(_legacyDatabase);
  }

  static Future<JSAny?> _result(web.IDBRequest request) {
    final result = Completer<JSAny?>();
    request.onsuccess = ((web.Event _) => result.complete(request.result)).toJS;
    request.onerror = ((web.Event _) => result.completeError(
      const FileSystemException('Browser storage is unavailable'),
    )).toJS;
    return result.future;
  }

  static Future<void> _commit(String path, String? data) async {
    final db = _database;
    if (db == null) {
      throw const FileSystemException('Browser storage is closed');
    }
    final expected = _versions[path] ?? 0;
    final tx = db.transaction('files'.toJS, 'readwrite');
    final done = Completer<void>();
    Object? failure;
    tx.oncomplete = ((web.Event _) => done.complete()).toJS;
    tx.onabort = ((web.Event _) => done.completeError(
      failure ?? const FileSystemException('Browser storage write failed'),
    )).toJS;
    tx.onerror = ((web.Event _) {}).toJS;
    final store = tx.objectStore('files');
    final request = store.get(path.toJS);
    request.onsuccess = ((web.Event _) {
      final raw = request.result;
      final revision = raw.isUndefinedOrNull
          ? 0
          : (jsonDecode((raw as JSString).toDart) as Map)['revision'] as int;
      if (revision != expected) {
        failure = const FileSystemException(
          'Another tab changed this archive; reload before saving',
        );
        tx.abort();
        return;
      }
      // A tombstone makes a stale tab fail instead of resurrecting an erased vault.
      store.put(
        jsonEncode({'revision': expected + 1, 'data': data}).toJS,
        path.toJS,
      );
    }).toJS;
    await done.future;
    if (data == null) {
      _files.remove(path);
      _versions[path] = expected + 1;
    } else {
      _files[path] = data;
      _versions[path] = expected + 1;
    }
  }
}

class File {
  File(this.path);
  final String path;
  Directory get parent => Directory(path.substring(0, path.lastIndexOf('/')));
  bool existsSync() => BrowserPrivateFiles._files.containsKey(path);
  Future<String> readAsString({Encoding encoding = utf8}) async {
    final value = BrowserPrivateFiles._files[path];
    if (value == null) {
      throw FileSystemException(
        'File is absent',
        path,
        const OSError('not found', 2),
      );
    }
    return value;
  }

  Future<File> writeAsString(
    String value, {
    bool flush = false,
    Encoding encoding = utf8,
  }) async {
    if (path.endsWith('.tmp')) {
      BrowserPrivateFiles._files[path] = value;
    } else {
      await BrowserPrivateFiles._commit(path, value);
    }
    return this;
  }

  Future<File> rename(String target) async {
    final value = await readAsString();
    await BrowserPrivateFiles._commit(target, value);
    BrowserPrivateFiles._files.remove(path);
    return File(target);
  }

  Future<File> delete({bool recursive = false}) async {
    if (!existsSync()) {
      throw FileSystemException(
        'File is absent',
        path,
        const OSError('not found', 2),
      );
    }
    if (path.endsWith('.tmp')) {
      BrowserPrivateFiles._files.remove(path);
    } else {
      await BrowserPrivateFiles._commit(path, null);
    }
    return this;
  }
}

class Directory {
  Directory(this.path);
  final String path;
  Future<Directory> create({bool recursive = false}) async => this;
}
