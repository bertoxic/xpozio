import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'sources.dart';
import 'types.dart';

class HttpToolPlugin {
  HttpToolPlugin._(this.name, this.description, this.endpoint, this.parameter);

  factory HttpToolPlugin.fromJson(Json data) {
    onlyKeys(data, {'name', 'description', 'endpoint', 'parameter'});
    final name = requiredText(data, 'name', max: 48);
    final description = requiredText(data, 'description', max: 240);
    final raw = requiredText(data, 'endpoint', max: 750);
    final endpoint = publicAddress(raw);
    final parameter = requiredText(data, 'parameter', max: 32);
    if (endpoint.hasQuery ||
        Uri.parse(raw).hasFragment ||
        !RegExp(r'^[a-zA-Z][a-zA-Z0-9_]*$').hasMatch(parameter) ||
        redact(raw) != raw ||
        redact(name) != name ||
        redact(description) != description) {
      throw const FormatException(
        'Use a public HTTPS endpoint without credentials, parameters or fragments, and a simple parameter name.',
      );
    }
    return HttpToolPlugin._(name, description, endpoint, parameter);
  }

  final String name;
  final String description;
  final Uri endpoint;
  final String parameter;

  String get id => 'plugin_${sha256.convert(utf8.encode(jsonEncode(toJson()))).toString()}';

  Json toJson() => {
    'name': name,
    'description': description,
    'endpoint': endpoint.toString(),
    'parameter': parameter,
  };
}
