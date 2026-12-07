import 'package:flutter/services.dart';
import 'api.dart';

class MobileTools {
  static const channel = MethodChannel('com.watermeterai.mobile/tools');
  static bool isHeif(Uint8List bytes) {
    if (bytes.length < 12 || String.fromCharCodes(bytes.sublist(4, 8)) != 'ftyp') return false;
    for (var i = 8; i + 4 <= bytes.length && i < 48; i += 4) {
      if (['heic', 'heix', 'hevc', 'hevx', 'mif1', 'msf1'].contains(String.fromCharCodes(bytes.sublist(i, i + 4)))) return true;
    }
    return false;
  }
  static Future<Uint8List> preparePhoto(Uint8List bytes) async {
    if (bytes.isEmpty || bytes.length > 20 * 1024 * 1024) throw const ApiFailure('image_size');
    if (!isHeif(bytes)) { imageExtension(bytes); return bytes; }
    try {
      final jpeg = await channel.invokeMethod<Uint8List>('convertHeic', bytes);
      if (jpeg == null || imageExtension(jpeg) != 'jpg') throw const ApiFailure('heic_conversion');
      return jpeg;
    } catch (_) { throw const ApiFailure('heic_conversion'); }
  }
  static Future<void> exportCsv(String csv) async {
    await channel.invokeMethod('exportCsv', {'text': csv, 'name': 'watermeter-readings.csv'});
  }
  static Future<bool> requestNotifications() async =>
      await channel.invokeMethod<bool>('requestNotifications') ?? false;
  static Future<void> notify(String title, String body) async {
    await channel.invokeMethod('notify', {'title': title, 'body': body});
  }
}
