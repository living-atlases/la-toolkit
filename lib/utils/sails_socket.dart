import 'package:socket_io_client/socket_io_client.dart' as socket_io;

/// Requests to the backend over its socket, the way sails.io.js sends them:
/// the method as the event, and the url, headers and data as its payload.
/// Sails answers with an acknowledgement, which is ignored here: the live sync
/// only needs the socket subscribed (projects-subs) and its presence told.
///
/// It replaces the sails_io package (0.0.2, MIT, The Sailscasts Company),
/// which needs the socket.io 2 client; the backend speaks socket.io 4.
class SailsSocket {
  SailsSocket(this.socket);

  final socket_io.Socket socket;

  void get({required String url, Map<String, dynamic>? data}) =>
      _request('get', url, data);

  void post({required String url, Map<String, dynamic>? data}) =>
      _request('post', url, data);

  void _request(String method, String url, Map<String, dynamic>? data) {
    socket.emitWithAck(
      method,
      <String, dynamic>{
        'method': method,
        'headers': <String, dynamic>{},
        'data': data ?? <String, dynamic>{},
        'url': url.trim(),
      },
      ack: (dynamic _) {},
    );
  }
}
