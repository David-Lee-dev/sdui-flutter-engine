import 'dart:async';

import 'package:sdui_engine/sdui_engine.dart';

import 'test_ticker_mode_source.dart';

void bootGlobalState(
  GlobalState state, {
  String root = 'global',
  NetworkClient? networkClient,
  AppStorage? appStorage,
  List<ExternalCommand> commands = const [],
  Map<String, Object? Function(List<Object?>)> functions = const {},
  void Function(String)? logOutput,
}) {
  const services = _UnusedServices();
  Engine.initialize(
    networkClient: networkClient ?? services,
    appStorage: appStorage ?? services,
    secureStorage: services,
    imageSource: const AssetImageSource(),
    videoSource: const AssetVideoSource(),
    tickerMode: const TestTickerModeSource(),
    globalState: state,
    globalStateRoot: root,
    externalCommands: commands,
    functions: functions,
    logOutput: logOutput,
  );
}

final class ControlledGlobalState implements GlobalState {
  ControlledGlobalState([Map<String, Object?> initial = const {}])
    : _store = MemoryGlobalState(initial);

  final MemoryGlobalState _store;
  final source = StreamController<Set<String>>.broadcast(sync: true);
  final writes = <Map<String, Object?>>[];
  final reads = <String>[];
  final invalid = <String, Object>{};
  var keyEnumerations = 0;
  var holdEvents = false;
  final held = <String>{};
  Future<void> Function()? beforeWrite;
  Future<void> Function()? beforeClear;

  @override
  Stream<Set<String>> get changes => source.stream;

  @override
  Iterable<String> get keys {
    keyEnumerations++;
    return {..._store.keys, ...invalid.keys};
  }

  @override
  Object? read(String key) {
    reads.add(key);
    return invalid[key] ?? _store.read(key);
  }

  @override
  Future<void> write(Map<String, Object?> values) async {
    writes.add(values);
    await beforeWrite?.call();
    final previous = {for (final key in values.keys) key: _store.read(key)};
    await _store.write(values);
    _emit({
      for (final key in values.keys)
        if (!identical(previous[key], _store.read(key))) key,
    });
  }

  @override
  Future<void> clear() async {
    await beforeClear?.call();
    final removed = _store.keys.toSet();
    await _store.clear();
    _emit(removed);
  }

  void publish() {
    if (held.isEmpty) return;
    source.add(Set.of(held));
    held.clear();
  }

  void _emit(Set<String> changed) {
    if (changed.isEmpty) return;
    if (holdEvents) {
      held.addAll(changed);
    } else {
      source.add(changed);
    }
  }
}

final class _UnusedServices
    implements NetworkClient, AppStorage, SecureStorage {
  const _UnusedServices();

  @override
  Future<NetworkResult> send(NetworkRequest request) async =>
      const NetworkResult();

  @override
  Object? get(String key) => null;

  @override
  Future<void> set(String key, Object? value) async {}

  @override
  Future<void> delete(String key) async {}

  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async {}
}
