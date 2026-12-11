import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:la_toolkit/components/term_dialog.dart';

void main() {
  setUpAll(() => dotenv.testLoad(fileInput: 'HTTPS=false'));

  test('a terminal goes through the backend, with its port and a final slash', () {
    // A desktop or an ssh tunnel: the backend's port is part of the address.
    expect(
      TermDialog.termUrl(2011, 'localhost:2010', true),
      'http://localhost:2010/ttyd2011/',
    );
    // Behind a proxy, as before: no port in the address.
    expect(
      TermDialog.termUrl(2042, 'toolkit.example.org', true),
      'http://toolkit.example.org/ttyd2042/',
    );
  });

  test('TERM_PROXY=false keeps a port per terminal', () {
    expect(
      TermDialog.termUrl(2011, 'localhost:2010', false),
      'http://localhost:2011/',
    );
  });
}
