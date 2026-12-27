import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cafofo_mobile/config/app_config.dart';
import 'package:cafofo_mobile/services/media_scanner.dart';
import 'package:cafofo_mobile/services/media_store_service.dart';
import 'package:cafofo_mobile/services/scan_report.dart';
import 'package:cafofo_mobile/views/gallery_page.dart';

/// Contrato do #151: scan via MediaStore, pastas incluídas pela
/// pessoa e relatório nomeado — nada de branco silencioso.
void main() {
  group('AppConfig.extraScanFolders', () {
    test('persiste no JSON e volta igual', () {
      const config = AppConfig(
        serverUrl: 'https://cafofo.lohn.in',
        username: 'lumen',
        extraScanFolders: ['/storage/emulated/0/Estudos', '/sdcard/Livros'],
      );
      final volta = AppConfig.fromJson(config.toJson());
      expect(volta.extraScanFolders,
          ['/storage/emulated/0/Estudos', '/sdcard/Livros']);
    });

    test('config antiga sem o campo nasce com a lista vazia', () {
      final volta = AppConfig.fromJson(const {
        'serverUrl': 'https://cafofo.lohn.in',
        'username': 'lumen',
        'password': 'x',
        'retentionDays': 90,
      });
      expect(volta.extraScanFolders, isEmpty);
    });
  });

  group('MediaStoreEntry.fromMap', () {
    Map<String, Object?> mapa({
      String path = '/storage/emulated/0/Pictures/WhatsApp Images/IMG-1.jpg',
      String name = 'IMG-1.jpg',
      String relativePath = 'Pictures/WhatsApp Images/',
      String mime = 'image/jpeg',
    }) =>
        {
          'path': path,
          'name': name,
          'size': 1234,
          'modified': 1766000000000,
          'mime': mime,
          'relativePath': relativePath,
        };

    test('origem WhatsApp sai do caminho relativo', () {
      final entry = MediaStoreEntry.fromMap(mapa());
      expect(entry, isNotNull);
      expect(entry!.source, 'WhatsApp');
      expect(entry.size, 1234);
    });

    test('screenshot é reconhecido', () {
      final entry = MediaStoreEntry.fromMap(mapa(
        path: '/storage/emulated/0/DCIM/Screenshots/shot.png',
        name: 'shot.png',
        relativePath: 'DCIM/Screenshots/',
        mime: 'image/png',
      ));
      expect(entry!.source, 'Screenshots');
    });

    test('extensão fora do suporte é recusada', () {
      final entry = MediaStoreEntry.fromMap(mapa(
        path: '/storage/emulated/0/Download/apostila.pdf',
        name: 'apostila.pdf',
        relativePath: 'Download/',
        mime: 'application/pdf',
      ));
      expect(entry, isNull);
    });

    test('vídeo suportado entra', () {
      final entry = MediaStoreEntry.fromMap(mapa(
        path: '/storage/emulated/0/DCIM/Camera/VID-1.mp4',
        name: 'VID-1.mp4',
        relativePath: 'DCIM/Camera/',
        mime: 'video/mp4',
      ));
      expect(entry, isNotNull);
      expect(entry!.source, 'Camera');
    });
  });

  group('MediaStoreService.hashEntries', () {
    test('hasheia os arquivos reais e nomeia os que sumiram', () async {
      final dir = await Directory.systemTemp.createTemp('cafofo-ms-test');
      addTearDown(() => dir.delete(recursive: true));
      final foto = File('${dir.path}/foto.jpg');
      await foto.writeAsString('conteudo-da-foto');
      final esperado =
          sha256.convert(await foto.readAsBytes()).toString();

      final ok = MediaStoreEntry(
        path: foto.path,
        name: 'foto.jpg',
        size: 16,
        modified: DateTime(2026, 12, 27),
        mimeType: 'image/jpeg',
        relativePath: 'DCIM/Camera/',
      );
      final sumido = MediaStoreEntry(
        path: '${dir.path}/sumiu.jpg',
        name: 'sumiu.jpg',
        size: 10,
        modified: DateTime(2026, 12, 27),
        mimeType: 'image/jpeg',
        relativePath: 'DCIM/Camera/',
      );

      final resultado = await MediaStoreService.hashEntries([ok, sumido]);
      expect(resultado.items, hasLength(1));
      expect(resultado.items.single.sha256, esperado);
      expect(resultado.items.single.id, esperado);
      expect(resultado.unreadablePaths, ['${dir.path}/sumiu.jpg']);
    });
  });

  group('MediaScanner.scanFoldersDetailed', () {
    test('desce subpastas, ignora extensão fora do suporte e nomeia a '
        'pasta que não existe', () async {
      final raiz = await Directory.systemTemp.createTemp('cafofo-folders');
      addTearDown(() => raiz.delete(recursive: true));
      final pasta = Directory('${raiz.path}/Estudos');
      final sub = Directory('${pasta.path}/aulas');
      await sub.create(recursive: true);
      await File('${pasta.path}/foto.jpg').writeAsString('a');
      await File('${sub.path}/print.png').writeAsString('b');
      await File('${pasta.path}/notas.txt').writeAsString('c');

      const scanner = MediaScanner();
      final resultado = await scanner
          .scanFoldersDetailed([pasta.path, '${raiz.path}/NaoExiste']);

      expect(resultado.items, hasLength(2));
      expect(resultado.items.map((i) => i.fileName),
          containsAll(['foto.jpg', 'print.png']));
      // Origem: a pasta incluída, quando o caminho não diz outra coisa.
      expect(resultado.items.map((i) => i.source).toSet(), {'Estudos'});
      expect(resultado.failures, hasLength(1));
      expect(resultado.failures.single.path, '${raiz.path}/NaoExiste');
      expect(resultado.failures.single.error,
          contains('ERR_SCAN_PASTA_INACESSIVEL'));
    });

    test('lista vazia de pastas não falha nem inventa item', () async {
      const scanner = MediaScanner();
      final resultado = await scanner.scanFoldersDetailed(const []);
      expect(resultado.items, isEmpty);
      expect(resultado.failures, isEmpty);
    });
  });

  group('ScanReport.resumo', () {
    test('sem permissão, o resumo nomeia o erro', () {
      const report = ScanReport(permissionGranted: false);
      expect(report.resumo, contains('ERR_SCAN_SEM_PERMISSAO'));
    });

    test('com itens, o resumo conta por fonte e nomeia a pasta falha',
        () {
      const report = ScanReport(
        permissionGranted: true,
        mediaStoreCount: 3,
        folderCount: 2,
        folderFailures: [
          ScanFolderFailure('/storage/emulated/0/Secreta',
              'ERR_SCAN_PASTA_INACESSIVEL: /storage/emulated/0/Secreta (Permission denied)'),
        ],
      );
      expect(report.totalItems, 5);
      expect(report.resumo, contains('5'));
      expect(report.resumo, contains('/storage/emulated/0/Secreta'));
    });

    test('vazio de verdade diz que varreu e não achou', () {
      const report = ScanReport(permissionGranted: true);
      expect(report.resumo.toLowerCase(), contains('nenhuma'));
      expect(report.resumo, isNot(contains('ERR_SCAN')));
    });

    test('vazio com pasta inacessível nomeia a pasta, não some', () {
      const report = ScanReport(
        permissionGranted: true,
        folderFailures: [
          ScanFolderFailure('/sdcard/Fechada',
              'ERR_SCAN_PASTA_INACESSIVEL: /sdcard/Fechada (Permission denied)'),
        ],
      );
      expect(report.resumo, contains('/sdcard/Fechada'));
    });
  });

  testWidgets('galeria mostra o motivo quando a permissão falta',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: GalleryPage(
          items: [],
          scanReport: ScanReport(permissionGranted: false),
          onTriggerOffload: _noop,
        ),
      ),
    );
    expect(find.textContaining('ERR_SCAN_SEM_PERMISSAO'), findsWidgets);
  });
}

void _noop() {}
