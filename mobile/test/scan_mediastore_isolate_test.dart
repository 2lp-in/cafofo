// Testes da travessia do hash do MediaStore (#159).
//
// O defeito: o passo do MediaStore despachava o `Isolate.run`
// com uma closure nascida dentro do método da tela
// (`_handleScanMedia`) — o grafo capturado alcançava o
// `WidgetsFlutterBinding`, o Dart recusava a mensagem
// ("object is unsendable") e o passo morria com
// `ERR_SCAN_MEDIASTORE`, reproduzido na bancada contra a
// dev.297. A suíte antiga chamava `hashEntries` direto, sem
// cruzar isolate, e por isso não pegou.
//
// Estes testes exercitam o despacho na forma em que a tela o
// chama: a função de topo `hashMediaStoreInIsolate`, que
// copia as entradas pra local e cruza o isolate com a
// closure capturando só a cópia — o molde de
// `scanFoldersInIsolate` do passo das pastas (#155).
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cafofo_mobile/services/media_store_service.dart';

void main() {
  group('despacho do hash do MediaStore (caminho da tela)', () {
    MediaStoreEntry entrada(String path, String name) {
      final entry = MediaStoreEntry.fromMap({
        'path': path,
        'name': name,
        'size': 3,
        'modified': 1766000000000,
        'mime': 'image/jpeg',
        'relativePath': 'DCIM/Camera/',
      });
      expect(entry, isNotNull);
      return entry!;
    }

    test('itens voltam hasheados do outro lado do isolate', () async {
      final root = await Directory.systemTemp.createTemp('cafofo_159_');
      addTearDown(() => root.delete(recursive: true));
      final foto = File('${root.path}/foto.jpg');
      await foto.writeAsBytes([10, 20, 30]);
      final esperado = sha256.convert([10, 20, 30]).toString();

      final result = await hashMediaStoreInIsolate([
        entrada(foto.path, 'foto.jpg'),
      ]);

      expect(result.unreadablePaths, isEmpty);
      expect(result.items, hasLength(1));
      final item = result.items.single;
      expect(item.sha256, esperado);
      expect(item.id, esperado);
      expect(item.fileName, 'foto.jpg');
      expect(item.fileSize, 3);
      expect(item.source, 'Camera');
    });

    test('arquivo que sumiu entra nos ilegíveis, não some', () async {
      final result = await hashMediaStoreInIsolate([
        entrada('/caminho/que/nao/existe/cafofo-159.jpg', 'sumida.jpg'),
      ]);

      expect(result.items, isEmpty);
      expect(
          result.unreadablePaths, ['/caminho/que/nao/existe/cafofo-159.jpg']);
    });

    test('lista vazia volta vazia, sem exceção', () async {
      final result = await hashMediaStoreInIsolate(const []);

      expect(result.items, isEmpty);
      expect(result.unreadablePaths, isEmpty);
    });
  });
}
