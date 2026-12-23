import 'dart:io';

import 'package:PiliPlus/http/retry_interceptor.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);
  final ResponseBody Function(RequestOptions options, int count) respond;
  final requests = <({String url, Map<String, dynamic> headers})>[];

  @override
  Future<ResponseBody> fetch(options, requestStream, cancelFuture) async {
    await requestStream?.drain<void>();
    requests.add((url: '${options.uri}', headers: {...options.headers}));
    return respond(options, requests.length);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  (Dio, _Adapter) create(
    ResponseBody Function(RequestOptions options, int count) respond,
  ) {
    final adapter = _Adapter(respond);
    final dio = Dio()..httpClientAdapter = adapter;
    dio.interceptors.add(RetryInterceptor(dio, 2, 1));
    return (dio, adapter);
  }

  ResponseBody failOnce(DioException error, int count) =>
      count == 1 ? throw error : ResponseBody.fromString('ok', 200);

  DioException sendTimeout(RequestOptions options) => DioException.sendTimeout(
    timeout: Duration.zero,
    requestOptions: options,
  );

  DioException refused(RequestOptions options) => DioException.connectionError(
    requestOptions: options,
    reason: '',
    error: const SocketException('refused'),
  );

  test('GET is retried', () async {
    final (dio, adapter) = create((o, n) => failOnce(sendTimeout(o), n));
    expect((await dio.get('https://a.com/')).data, 'ok');
    expect(adapter.requests, hasLength(2));
  });

  test('POST is not retried once it may have arrived', () async {
    final (dio, adapter) = create((o, n) => failOnce(sendTimeout(o), n));
    await expectLater(dio.post('https://a.com/'), throwsA(isA<DioException>()));
    expect(adapter.requests, hasLength(1));
  });

  test('POST is retried when there was no connection, forms too', () async {
    final (dio, adapter) = create((o, n) => failOnce(refused(o), n));
    final res = await dio.post(
      'https://a.com/',
      data: FormData.fromMap({'a': 1}),
    );
    expect(res.data, 'ok');
    expect(adapter.requests, hasLength(2));
  });

  Future<Map<String, dynamic>> redirect(String location) async {
    final (dio, adapter) = create(
      (_, count) => count == 1
          ? ResponseBody.fromString(
              '',
              302,
              headers: {
                'location': [location],
              },
            )
          : ResponseBody.fromString('ok', 200),
    );
    await dio.get(
      'https://a.com/x',
      options: Options(headers: {'cookie': 'secret', 'x': '1'}),
    );
    return adapter.requests.last.headers;
  }

  test('cookies are not sent to the host of a redirect', () async {
    final headers = await redirect('https://b.com/');
    expect(headers, isNot(contains('cookie')));
    expect(headers, containsPair('x', '1'));
    expect(await redirect('http://a.com/'), isNot(contains('cookie')));
  });

  test('cookies are kept within the host', () async {
    expect(await redirect('/y'), containsPair('cookie', 'secret'));
  });
}
