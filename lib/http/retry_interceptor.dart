import 'dart:async';
import 'dart:io' show HttpHeaders, SocketException;

import 'package:dio/dio.dart';
import 'package:http2/http2.dart';

class RetryInterceptor extends Interceptor {
  final Dio _client;
  final int _count;
  final int _delay;

  RetryInterceptor(this._client, this._count, this._delay);

  /// Whether sending the request again can't make the server handle it twice.
  static bool _isSafeToRetry(DioException err) {
    switch (err.requestOptions.method.toUpperCase()) {
      case 'GET' || 'HEAD':
        return true;
    }
    // The connection was never established.
    return err.type == DioExceptionType.connectionTimeout ||
        (err.type == DioExceptionType.connectionError &&
            err.error is SocketException);
  }

  /// A [FormData] can only be sent once.
  static void _renewData(RequestOptions options) {
    if (options.data case final FormData data when data.isFinalized) {
      options.data = data.clone();
    }
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    if (err.requestOptions.responseType == ResponseType.stream) {
      return handler.next(err);
    }
    if (err.response != null) {
      final options = err.requestOptions;
      if (options.followRedirects && options.maxRedirects > 0) {
        final status = err.response!.statusCode;
        if (status != null && 300 <= status && status < 400) {
          var redirectUrl = err.response!.headers.value('location');
          if (redirectUrl != null) {
            var uri = Uri.parse(redirectUrl);
            if (!uri.hasScheme) {
              uri = options.uri.resolveUri(uri);
              redirectUrl = uri.toString();
            }
            final origin = options.uri;
            (options..path = redirectUrl).maxRedirects--;
            if (origin.host != uri.host ||
                (origin.scheme == 'https' && uri.scheme != 'https')) {
              // The account's interceptor adds the cookies of the new host.
              options.headers.removeWhere(
                (key, _) => const {
                  HttpHeaders.cookieHeader,
                  HttpHeaders.authorizationHeader,
                }.contains(key.toLowerCase()),
              );
            }
            if (status == 303) {
              options
                ..data = null
                ..method = 'GET';
            }
            _renewData(options);
            _client
                .fetch(options)
                .then(
                  (i) => handler.resolve(
                    i
                      ..redirects.add(
                        RedirectRecord(status, options.method, uri),
                      )
                      ..isRedirect = true,
                  ),
                )
                .onError<DioException>((error, _) => handler.next(error));
            return;
          }
        }
      }
      return handler.next(err);
    } else {
      switch (err.type) {
        case DioExceptionType.connectionError:
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.unknown:
          if ((err.requestOptions.extra['_rt'] ??= 0) < _count &&
              _isSafeToRetry(err) &&
              err.error
                  is! TransportConnectionException // 网络中断, 此时请求可能已经被服务器所接收
                  ) {
            Timer(
              Duration(
                milliseconds: ++err.requestOptions.extra['_rt'] * _delay,
              ),
              () {
                _renewData(err.requestOptions);
                _client
                    .fetch(err.requestOptions)
                    .then(handler.resolve)
                    .onError<DioException>((error, _) => handler.reject(error));
              },
            );
          } else {
            handler.next(err);
          }
          return;
        default:
          return handler.next(err);
      }
    }
  }

  RetryInterceptor copyWith({Dio? client, int? count, int? delay}) =>
      .new(client ?? _client, count ?? _count, delay ?? _delay);
}
