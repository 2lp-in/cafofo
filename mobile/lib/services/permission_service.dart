import 'dart:io';
import 'package:flutter/services.dart';

/// O canal nativo de permissões falhou (#155): a chamada não
/// se completou, então NÃO se sabe se há permissão. Responder
/// "concedido" por omissão era o fallback silencioso que esta
/// exceção existe pra impedir — quem chama decide e nomeia.
class PermissionChannelException implements Exception {
  final String message;

  const PermissionChannelException(this.message);

  @override
  String toString() => message;
}

class PermissionService {
  static const MethodChannel _channel =
      MethodChannel('in.twolp.cafofo/permissions');

  /// Solicita permissões de leitura de mídia/armazenamento.
  /// Em Android, invoca o diálogo nativo do sistema operacional.
  /// Em outras plataformas (Desktop, Linux, testes), retorna true imediatamente.
  ///
  /// Se o canal nativo falhar, lança [PermissionChannelException]
  /// — nunca devolve `true` por omissão (#155).
  static Future<bool> requestStoragePermissions() async {
    if (!Platform.isAndroid) {
      return true;
    }
    return requestStoragePermissionsViaChannel();
  }

  /// O núcleo que fala com o canal nativo, sem o portão de
  /// plataforma — separado pra ser testável fora do Android
  /// (#155). Canal falho lança [PermissionChannelException].
  static Future<bool> requestStoragePermissionsViaChannel() async {
    try {
      final granted =
          await _channel.invokeMethod<bool>('requestStoragePermissions');
      return granted ?? false;
    } catch (e) {
      throw PermissionChannelException('ERR_SCAN_PERMISSAO_CANAL: $e');
    }
  }

  /// Verifica se as permissões de leitura de mídia já estão concedidas.
  /// Canal falho lança [PermissionChannelException], como em
  /// [requestStoragePermissions] (#155).
  static Future<bool> hasStoragePermissions() async {
    if (!Platform.isAndroid) {
      return true;
    }
    return hasStoragePermissionsViaChannel();
  }

  /// O núcleo de [hasStoragePermissions] sem o portão de
  /// plataforma (#155).
  static Future<bool> hasStoragePermissionsViaChannel() async {
    try {
      final granted =
          await _channel.invokeMethod<bool>('hasStoragePermissions');
      return granted ?? false;
    } catch (e) {
      throw PermissionChannelException('ERR_SCAN_PERMISSAO_CANAL: $e');
    }
  }
}
