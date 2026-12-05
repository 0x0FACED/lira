import 'dart:typed_data';

import 'epub_parser.dart';
import 'fb2_parser_stub.dart'
    if (dart.library.io) 'fb2_parser_io.dart'
    as platform;

/// Reads local FictionBook XML, optionally inside a ZIP, into the EPUB reader's
/// chapter model. ZIP entries are validated and never extracted to disk.
class Fb2Parser {
  /// Parse source bytes. Native platforms do decoding on a worker isolate.
  static Future<ParsedEpub> parse(Uint8List bytes, {required bool zipped}) {
    return platform.parseBytes(bytes, zipped: zipped);
  }

  /// Parse a local file on a worker isolate, closing it before returning.
  /// File paths are supported on native platforms only.
  static Future<ParsedEpub> parseFile(String path, {required bool zipped}) {
    return platform.parseFile(path, zipped: zipped);
  }
}
