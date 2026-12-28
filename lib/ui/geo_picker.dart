import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../core/geo.dart';
import '../services/geo.dart';
import 'tokens.dart';
import '../core/i18n.dart';

/// Экран «Место» (wiki geonotify): метка на карте или по адресу, радиус, «Когда приду / Когда уйду».
/// Результат: `(place,)` — сохранить, `(null,)` — убрать место, `null` — назад без изменений.
Future<(GeoPlace?,)?> pickGeo(BuildContext context, GeoPlace? current) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => _GeoPicker(current)));

class _GeoPicker extends StatefulWidget {
  const _GeoPicker(this.current);
  final GeoPlace? current;

  @override
  State<_GeoPicker> createState() => _GeoPickerState();
}

class _GeoPickerState extends State<_GeoPicker> {
  final _map = MapController();
  final _q = TextEditingController();
  late GeoPlace? _p = widget.current == null ? null : GeoPlace.fromRow(widget.current!.toRow());
  List<GeoPlace>? _found;
  bool _searching = false;
  int _labelReq = 0; // ответ старого запроса адреса не затирает новый

  @override
  void initState() {
    super.initState();
    if (_p == null) {
      GeoService.here().then((pos) {
        if (pos != null && mounted && _p == null) _map.move(LatLng(pos.latitude, pos.longitude), 15);
      });
    }
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _setPoint(LatLng ll) async {
    final req = ++_labelReq;
    setState(() => _p = GeoPlace(
        label: '…', lat: ll.latitude, lng: ll.longitude, radiusM: _p?.radiusM ?? 200, onEnter: _p?.onEnter ?? true));
    final label = await GeoService.address(ll.latitude, ll.longitude);
    if (mounted && req == _labelReq) setState(() => _p!.label = label);
  }

  Future<void> _search() async {
    final q = _q.text.trim();
    if (q.isEmpty) return;
    setState(() => _searching = true);
    try {
      final r = await GeoService.search(q);
      if (mounted) setState(() => _found = r);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tr('Адрес не найден: {0}', [e]))));
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  void _choose(GeoPlace f) {
    _labelReq++;
    setState(() {
      _p = GeoPlace(label: f.label, lat: f.lat, lng: f.lng, radiusM: _p?.radiusM ?? 200, onEnter: _p?.onEnter ?? true);
      _found = null;
      _q.clear();
    });
    FocusScope.of(context).unfocus();
    _map.move(LatLng(f.lat, f.lng), 15);
  }

  /// Круг целиком в кадре: 5 км иначе шире экрана и не виден.
  void _fitCircle(GeoPlace p) {
    final d = p.radiusM / 111320; // градусов широты в метрах
    final dl = d / math.max(0.01, math.cos(p.lat * math.pi / 180));
    _map.fitCamera(CameraFit.bounds(
        bounds: LatLngBounds(LatLng(p.lat - d, p.lng - dl), LatLng(p.lat + d, p.lng + dl)), padding: const EdgeInsets.all(32)));
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.pal;
    final p = _p;
    final center = p == null ? const LatLng(55.7558, 37.6173) : LatLng(p.lat, p.lng);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('Место')),
        actions: [
          if (widget.current != null)
            IconButton(tooltip: tr('Убрать место'), icon: const Icon(LucideIcons.trash2), onPressed: () => Navigator.pop(context, (null,))),
          IconButton(
            tooltip: tr('Готово'),
            icon: const Icon(LucideIcons.check),
            onPressed: p == null || p.label == '…' ? null : () => Navigator.pop(context, (p,)),
          ),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: TextField(
            controller: _q,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _search(),
            decoration: InputDecoration(
              hintText: tr('Ввести другой адрес'),
              prefixIcon: const Icon(LucideIcons.search, size: Sz.iconSmall),
              suffixIcon: _searching
                  ? const Padding(padding: EdgeInsets.all(14), child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)))
                  : null,
            ),
          ),
        ),
        Expanded(
          child: Stack(children: [
            FlutterMap(
              mapController: _map,
              options: MapOptions(initialCenter: center, initialZoom: p == null ? 11 : 15, onTap: (_, ll) => _setPoint(ll)),
              children: [
                TileLayer(urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', userAgentPackageName: 'dev.myplanner.my_planner'),
                if (p != null) ...[
                  CircleLayer(circles: [
                    CircleMarker(
                      point: LatLng(p.lat, p.lng),
                      radius: p.radiusM.toDouble(),
                      useRadiusInMeter: true,
                      color: context.accent.withValues(alpha: 0.2),
                      borderColor: context.accent,
                      borderStrokeWidth: 2,
                    ),
                  ]),
                  MarkerLayer(markers: [
                    Marker(
                      point: LatLng(p.lat, p.lng),
                      width: 36,
                      height: 36,
                      alignment: Alignment.topCenter,
                      child: Icon(LucideIcons.mapPin, size: 36, color: context.accent),
                    ),
                  ]),
                ],
                SimpleAttributionLayer.singleLink(text: '© OpenStreetMap'),
              ],
            ),
            if (_found != null)
              Material(
                color: pal.surface,
                child: _found!.isEmpty
                    ? ListTile(title: Text(tr('Ничего не найдено')))
                    : ListView(shrinkWrap: true, children: [
                        for (final f in _found!)
                          ListTile(leading: const Icon(LucideIcons.mapPin), title: Text(f.label, maxLines: 2), onTap: () => _choose(f)),
                      ]),
              ),
          ]),
        ),
        if (p == null)
          Padding(padding: EdgeInsets.all(16), child: Text(tr('Нажмите на карту, чтобы поставить метку')))
        else
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.label, maxLines: 2, overflow: TextOverflow.ellipsis, style: Ty.body.copyWith(color: pal.text)),
                Row(children: [
                  Text(tr('Радиус {0}', [radiusLabel(p.radiusM)]), style: Ty.caption.copyWith(color: pal.textSecondary)),
                  Expanded(
                    child: Slider(
                      value: p.radiusM.toDouble(),
                      min: GeoPlace.minRadius.toDouble(),
                      max: GeoPlace.maxRadius.toDouble(),
                      divisions: (GeoPlace.maxRadius - GeoPlace.minRadius) ~/ 100,
                      onChanged: (v) => setState(() => p.radiusM = v.round()),
                      onChangeEnd: (_) => _fitCircle(p),
                    ),
                  ),
                ]),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<bool>(
                    segments: [
                      ButtonSegment(value: true, label: Text(tr('Когда приду'))),
                      ButtonSegment(value: false, label: Text(tr('Когда уйду'))),
                    ],
                    selected: {p.onEnter},
                    onSelectionChanged: (s) => setState(() => p.onEnter = s.first),
                  ),
                ),
              ]),
            ),
          ),
      ]),
    );
  }
}

String radiusLabel(int m) => m < 1000 ? tr('{0} м', [m]) : tr('{0} км', [(m / 1000).toStringAsFixed(m % 1000 == 0 ? 0 : 1)]);
