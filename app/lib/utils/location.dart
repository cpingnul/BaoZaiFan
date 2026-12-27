import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// 当前位置信息（发送位置消息时使用）。
class LocationInfo {
  final double lat;
  final double lng;
  final String name;
  final String address;

  const LocationInfo({
    required this.lat,
    required this.lng,
    required this.name,
    required this.address,
  });
}

const MethodChannel _locationChannel = MethodChannel('baozaifan/location');

/// 获取当前位置。
/// Android 走系统定位（GPS / 网络定位 + 系统地理编码）；
/// Windows 通过 IP 定位接口获取大致位置。
Future<LocationInfo> getCurrentLocation() async {
  if (Platform.isAndroid) {
    final map = await _locationChannel.invokeMethod<Map>('getLocation');
    if (map == null) throw Exception('无法获取当前位置');
    final lat = (map['lat'] as num?)?.toDouble() ?? 0;
    final lng = (map['lng'] as num?)?.toDouble() ?? 0;
    if (lat == 0 && lng == 0) throw Exception('无法获取当前位置');
    return LocationInfo(
      lat: lat,
      lng: lng,
      name: (map['name'] as String?) ?? '我的位置',
      address: (map['address'] as String?) ?? '',
    );
  }
  if (Platform.isWindows) {
    final info = await _ipLocation();
    if (info != null) return info;
    throw Exception('无法获取位置，请检查网络连接');
  }
  throw UnsupportedError('当前平台暂不支持定位');
}

Future<LocationInfo?> _ipLocation() async {
  // 1) ip-api.com（中文地名）
  try {
    final info = await _fetchLocationJson(
      'http://ip-api.com/json/?lang=zh-CN&fields=status,lat,lon,city,regionName,country',
      (j) {
        if (j['status'] != 'success') return null;
        final lat = (j['lat'] as num?)?.toDouble();
        final lng = (j['lon'] as num?)?.toDouble();
        if (lat == null || lng == null) return null;
        final city = ((j['city'] as String?) ?? '').trim();
        final region = ((j['regionName'] as String?) ?? '').trim();
        final country = ((j['country'] as String?) ?? '').trim();
        final name = city.isNotEmpty ? city : (region.isNotEmpty ? region : country);
        final parts = <String>[
          if (region.isNotEmpty && region != name) region,
          if (country.isNotEmpty && country != name) country,
        ];
        return LocationInfo(
          lat: lat,
          lng: lng,
          name: name.isEmpty ? '我的位置' : name,
          address: parts.join('，'),
        );
      },
    );
    if (info != null) return info;
  } catch (_) {
    // 尝试下一个接口
  }
  // 2) ipwho.is（HTTPS）
  try {
    final info = await _fetchLocationJson('https://ipwho.is/', (j) {
      if (j['success'] == false) return null;
      final lat = (j['latitude'] as num?)?.toDouble();
      final lng = (j['longitude'] as num?)?.toDouble();
      if (lat == null || lng == null) return null;
      final city = ((j['city'] as String?) ?? '').trim();
      final region = ((j['region'] as String?) ?? '').trim();
      final country = ((j['country'] as String?) ?? '').trim();
      final name = city.isNotEmpty ? city : (region.isNotEmpty ? region : country);
      final parts = <String>[
        if (region.isNotEmpty && region != name) region,
        if (country.isNotEmpty && country != name) country,
      ];
      return LocationInfo(
        lat: lat,
        lng: lng,
        name: name.isEmpty ? '我的位置' : name,
        address: parts.join(', '),
      );
    });
    if (info != null) return info;
  } catch (_) {
    // 忽略
  }
  return null;
}

Future<LocationInfo?> _fetchLocationJson(
    String url, LocationInfo? Function(Map<String, dynamic>) parse) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  try {
    final req = await client.getUrl(Uri.parse(url));
    final resp = await req.close().timeout(const Duration(seconds: 6));
    final text = await resp.transform(utf8.decoder).join();
    final decoded = jsonDecode(text);
    if (decoded is! Map) return null;
    return parse(Map<String, dynamic>.from(decoded));
  } finally {
    client.close(force: true);
  }
}

/// 在地图中查看某个位置（打开系统浏览器 / 地图，使用 OpenStreetMap）。
Future<void> openLocationOnMap(double lat, double lng, String name) async {
  final url =
      'https://www.openstreetmap.org/?mlat=$lat&mlon=$lng#map=16/$lat/$lng';
  try {
    await _locationChannel.invokeMethod('openUrl', {'url': url});
  } catch (_) {
    // 忽略：平台不支持打开链接
  }
}
