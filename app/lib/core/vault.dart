import 'dart:convert';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/services.dart';

import 'api.dart';

/// Where the college password is kept: on this device only, locked by the system.
abstract class Vault {
  Future<Json?> read();
  Future<void> write(Json? value);

  static Vault forDevice() => Platform.isAndroid ? PhoneVault() : DesktopVault();
}

/// Encrypted with a key that Android keeps in its hardware-backed store. The background check reads it there too.
class PhoneVault implements Vault {
  static const _channel = MethodChannel('jobmanager/alerts');

  @override
  Future<Json?> read() async {
    final text = await _channel.invokeMethod<String>('mail_read');
    return text == null ? null : jsonDecode(text) as Json;
  }

  @override
  Future<void> write(Json? value) async {
    try {
      await _channel.invokeMethod<void>('mail_write', value == null ? null : jsonEncode(value));
    } on PlatformException {
      throw const ApiError('This phone couldn\'t store the password safely, so it wasn\'t saved');
    }
  }
}

/// The desktop's own keyring, which unlocks when you log in.
class DesktopVault implements Vault {
  DesktopVault([this._bus]);
  final DBusClient? _bus;
  static const _name = 'org.freedesktop.secrets', _secret = 'org.freedesktop.Secret';
  static final _attributes = DBusDict(DBusSignature('s'), DBusSignature('s'),
      {const DBusString('application'): const DBusString('jobmanager'), const DBusString('for'): const DBusString('college mail')});

  Future<T> _open<T>(Future<T> Function(DBusClient bus, DBusRemoteObject service, DBusValue session) work) async {
    final bus = _bus ?? DBusClient.session();
    try {
      final service = DBusRemoteObject(bus, name: _name, path: DBusObjectPath('/org/freedesktop/secrets'));
      final opened = await service.callMethod('$_secret.Service', 'OpenSession', [const DBusString('plain'), DBusVariant(const DBusString(''))]);
      return await work(bus, service, opened.values[1]);
    } on DBusServiceUnknownException {
      throw const ApiError('This computer has no keyring to keep the password in');
    } on DBusMethodResponseException {
      throw const ApiError('This computer\'s keyring didn\'t respond. Unlock it and try again');
    } on SocketException {
      throw const ApiError('This computer has no keyring to keep the password in');
    } finally {
      if (_bus == null) await bus.close();
    }
  }

  /// Some requests make the keyring ask you for its password first.
  Future<void> _prompt(DBusClient bus, DBusValue path) async {
    final p = path.asObjectPath();
    if (p.value == '/') return;
    final prompt = DBusRemoteObject(bus, name: _name, path: p);
    final done = DBusRemoteObjectSignalStream(object: prompt, interface: '$_secret.Prompt', name: 'Completed').first;
    await prompt.callMethod('$_secret.Prompt', 'Prompt', [const DBusString('')]);
    final answer = await done.timeout(const Duration(minutes: 2), onTimeout: () => throw const ApiError('The keyring stayed locked'));
    if (answer.values[0].asBoolean()) throw const ApiError('The keyring stayed locked');
  }

  Future<void> _unlock(DBusClient bus, DBusRemoteObject service, DBusObjectPath path) async {
    final r = await service.callMethod('$_secret.Service', 'Unlock', [DBusArray.objectPath([path])]);
    await _prompt(bus, r.values[1]);
  }

  Future<List<DBusObjectPath>> _items(DBusClient bus, DBusRemoteObject service) async {
    final found = await service.callMethod('$_secret.Service', 'SearchItems', [_attributes]);
    final locked = found.values[1].asObjectPathArray().toList();
    for (final item in locked) {
      await _unlock(bus, service, item);
    }
    return [...found.values[0].asObjectPathArray(), ...locked];
  }

  @override
  Future<Json?> read() => _open((bus, service, session) async {
        final items = await _items(bus, service);
        if (items.isEmpty) return null;
        final r = await DBusRemoteObject(bus, name: _name, path: items.first).callMethod('$_secret.Item', 'GetSecret', [session]);
        return jsonDecode(utf8.decode(r.values[0].asStruct()[2].asByteArray().toList())) as Json;
      });

  @override
  Future<void> write(Json? value) => _open((bus, service, session) async {
        if (value == null) {
          for (final item in await _items(bus, service)) {
            final r = await DBusRemoteObject(bus, name: _name, path: item).callMethod('$_secret.Item', 'Delete', []);
            await _prompt(bus, r.values[0]);
          }
          return;
        }
        final path = (await service.callMethod('$_secret.Service', 'ReadAlias', [const DBusString('default')])).values[0].asObjectPath();
        if (path.value == '/') throw const ApiError('This computer\'s keyring hasn\'t been set up yet');
        await _unlock(bus, service, path);
        final r = await DBusRemoteObject(bus, name: _name, path: path).callMethod('$_secret.Collection', 'CreateItem', [
          DBusDict.stringVariant({'$_secret.Item.Label': const DBusString('Job Manager: college mail'), '$_secret.Item.Attributes': _attributes}),
          DBusStruct([session, DBusArray.byte([]), DBusArray.byte(utf8.encode(jsonEncode(value))), const DBusString('application/json')]),
          const DBusBoolean(true),
        ]);
        await _prompt(bus, r.values[1]);
      });
}
