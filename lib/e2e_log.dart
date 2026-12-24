import 'dart:io';

final _file = File('${Directory.systemTemp.path}/e2e.txt');
void e2eLog(String text) =>
    _file.writeAsStringSync('$text\n', mode: FileMode.append);

Iterable<String> Function(Iterable<String> urls)? e2eUrls;
int? e2eFnval;
