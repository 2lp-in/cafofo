// Testes do caminho do handler da varredura (#155).
//
// O defeito: o passo das pastas incluídas despachava o
// `Isolate.run` com uma closure que referenciava a tela
// (`_config.extraScanFolders`) — objeto não enviável, o
// isolate lançava na largada e o handler morria antes de
// gravar relatório e itens: galeria muda em ~0,5s.
//
// Estes testes exercitam as peças na forma em que a tela as
// chama: o despacho das pastas pela função de produção, o
// relatório de erro inesperado e o canal de permissão que
// NÃO pode responder "concedido" quando o nativo falha.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cafofo_mobile/services/media_scanner.dart';
import 'package:cafofo_mobile/services/permission_service.dart';
import 'package:cafofo_mobile/services/scan_report.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('despacho das pastas incluídas (caminho da tela)', () {
    test('lista os arquivos reais, com subpasta, via isolate', () async {
      final root = await Directory.systemTemp.createTemp('cafofo_155_');
      addTearDown(() => root.delete(recursive: true));
      await File('${root.path}/foto.jpg').writeAsBytes([1, 2, 3]);
      final sub = await Directory('${root.path}/sub').create();
      await File('${sub.path}/video.mp4').writeAsBytes([4, 5, 6, 7]);

      final result = await scanFoldersInIsolate([root.path]);

      expect(result.items, hasLength(2));
      expect(result.failures, isEmpty);
      final names = result.items.map((i) => i.fileName).toSet();
      expect(names, containsAll(<String>{'foto.jpg', 'video.mp4'}));
    });

    test('pasta inacessível vira falha nomeada, não exceção', () async {
      final result = await scanFoldersInIsolate(
        ['/caminho/que/nao/existe/cafofo-155'],
      );
      expect(result.items, isEmpty);
      expect(result.failures, hasLength(1));
      expect(
        result.failures.single.error,
        contains('ERR_SCAN_PASTA_INACESSIVEL'),
      );
    });
  });

  group('relatório de erro inesperado', () {
    test('o resumo é o erro nomeado e conta como problema', () {
      const report = ScanReport(
        permissionGranted: true,
        mediaStoreCount: 3,
        folderCount: 0,
        folderFailures: [],
        unreadablePaths: [],
        erroInesperado: 'ERR_SCAN_INESPERADO: boom de teste',
      );
      expect(report.resumo, 'ERR_SCAN_INESPERADO: boom de teste');
      expect(report.hasProblems, isTrue);
      // Os itens dos passos bons não se perdem no resumo.
      expect(report.totalItems, 3);
    });
  });

  group('canal de permissão', () {
    const channel = MethodChannel('in.twolp.cafofo/permissions');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('exceção do canal nativo lança — nunca vira "concedido"', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'ERR_TESTE', message: 'falhou');
      });

      // O núcleo do canal, sem o portão de plataforma: é ele
      // que não pode responder "concedido" quando o nativo
      // falha (#155).
      await expectLater(
        PermissionService.requestStoragePermissionsViaChannel(),
        throwsA(isA<PermissionChannelException>()),
      );
    });
  });
}
