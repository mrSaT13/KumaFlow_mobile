import 'package:flutter_test/flutter_test.dart';
import 'package:kumaflow/models/server_config.dart';

/// Секреты серверов не должны попадать в SharedPreferences: toJson по
/// умолчанию их не содержит, но старые записи (fromJson) читаются.
void main() {
  ServerConfig config() => ServerConfig(
        serverUrl: 'http://192.168.1.5:4533',
        username: 'admin',
        password: 'secret-password',
        clientCertificatePassword: 'secret-cert-password',
        apiToken: 'secret-api-token',
        subsonicApiKey: 'secret-subsonic-key',
      );

  test('toJson hides passwords by default', () {
    final json = config().toJson();
    expect(json.containsKey('password'), isFalse);
    expect(json.containsKey('clientCertificatePassword'), isFalse);
    expect(json.containsKey('apiToken'), isFalse);
    expect(json.containsKey('subsonicApiKey'), isFalse);
    expect(json['username'], 'admin');
  });

  test('toJson can include secrets for explicit export', () {
    final json = config().toJson(includeSecrets: true);
    expect(json['password'], 'secret-password');
    expect(json['clientCertificatePassword'], 'secret-cert-password');
    expect(json['apiToken'], 'secret-api-token');
    expect(json['subsonicApiKey'], 'secret-subsonic-key');
  });

  test('fromJson still reads legacy plaintext records', () {
    final legacy = {
      'serverUrl': 'http://192.168.1.5:4533',
      'username': 'admin',
      'password': 'old-password',
      'clientCertificatePassword': 'old-cert',
      'apiToken': 'old-token',
      'subsonicApiKey': 'old-key',
    };
    final cfg = ServerConfig.fromJson(legacy);
    expect(cfg.password, 'old-password');
    expect(cfg.clientCertificatePassword, 'old-cert');
    expect(cfg.apiToken, 'old-token');
    expect(cfg.subsonicApiKey, 'old-key');
  });
}
