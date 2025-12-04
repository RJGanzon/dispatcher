import 'dart:convert';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/theme/colors.dart';
import '../core/theme/theme_provider.dart';
import '../widgets/profile_dropdown.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

enum EmergencyType { flood, medical, police, fire }

class SOSRequest {
  final String phone;
  final LatLng location;
  final EmergencyType type;
  final double severity;
  final DateTime timestamp;

  const SOSRequest({
    required this.phone,
    required this.location,
    required this.type,
    required this.severity,
    required this.timestamp,
  });
}

class MapScreenDispatcher extends StatefulWidget {
  const MapScreenDispatcher({super.key});

  @override
  State<MapScreenDispatcher> createState() => _MapScreenDispatcherState();
}

class _MapScreenDispatcherState extends State<MapScreenDispatcher> {
  GoogleMapController? _mapController;
  final Set<Marker> _markers = {};
  final Set<Polyline> _polylines = {};
  final List<SOSRequest> _activeSOS = [];

  WebSocketChannel? _channel;
  bool _wsConnected = false;
  LatLng? _currentLocation;
  bool _locationLoading = true;
  StreamSubscription<Position>? _positionStream;

  static const LatLng _defaultLocation = LatLng(14.5995, 120.9842);

  @override
  void initState() {
    super.initState();
    _getCurrentLocation();
    _startLocationUpdates();
    _connectWebSocket();
  }

  @override
  void dispose() {
    _positionStream?.cancel();
    _channel?.sink.close();
    super.dispose();
  }

  Future<void> _getCurrentLocation() async {
    bool serviceEnabled;
    LocationPermission permission;

    serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      setState(() => _locationLoading = false);
      return;
    }

    permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        setState(() => _locationLoading = false);
        return;
      }
    }

    if (permission == LocationPermission.deniedForever) {
      setState(() => _locationLoading = false);
      return;
    }

    try {
      final position = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      );
      final location = LatLng(position.latitude, position.longitude);

      setState(() {
        _currentLocation = location;
        _locationLoading = false;
      });

      // Save to SharedPreferences
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('dispatcher_latitude', position.latitude);
      await prefs.setDouble('dispatcher_longitude', position.longitude);

      // Add dispatcher marker
      _addDispatcherMarker(location);

      // Center map on current location
      if (_mapController != null) {
        _mapController!.animateCamera(
          CameraUpdate.newLatLngZoom(location, 15),
        );
      }
    } catch (e) {
      debugPrint('Location error: $e');
      setState(() => _locationLoading = false);
    }
  }

  void _startLocationUpdates() {
    const LocationSettings locationSettings = LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 10, // Update every 10 meters
    );

    _positionStream = Geolocator.getPositionStream(
      locationSettings: locationSettings,
    ).listen((Position position) {
      final location = LatLng(position.latitude, position.longitude);
      if (mounted) {
        setState(() => _currentLocation = location);
        // Update dispatcher marker position
        _updateDispatcherMarker(location);
      }
    });
  }

  void _addDispatcherMarker(LatLng location) {
    _markers.add(
      Marker(
        markerId: const MarkerId('dispatcher'),
        position: location,
        infoWindow: const InfoWindow(title: 'You (Dispatcher)'),
        icon: BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueGreen),
      ),
    );
  }

  void _updateDispatcherMarker(LatLng location) {
    _markers.removeWhere((m) => m.markerId.value == 'dispatcher');
    _addDispatcherMarker(location);
    setState(() {}); // Trigger rebuild for marker update
  }

  void _connectWebSocket() {
    try {
      _channel = WebSocketChannel.connect(
        Uri.parse(
          'wss://evangeline-meteorlike-nonmeteorically.ngrok-free.dev/ws/dispatcher',
        ),
      );

      _channel!.stream.listen(
            (event) {
          debugPrint('WS raw event: $event');
          _handleWebSocketMessage(event);
        },
        onDone: () {
          debugPrint('WebSocket closed by server');
          if (mounted) {
            setState(() => _wsConnected = false);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('WebSocket connection closed')),
            );
          }
          Future.delayed(const Duration(seconds: 3), () {
            if (mounted) _connectWebSocket();
          });
        },
        onError: (error) {
          debugPrint('WebSocket error: $error');
          if (mounted) {
            setState(() => _wsConnected = false);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('WebSocket error: $error')),
            );
          }
          Future.delayed(const Duration(seconds: 5), () {
            if (mounted) _connectWebSocket();
          });
        },
      );

      if (mounted) {
        setState(() => _wsConnected = true);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('WebSocket connected')),
        );
      }
    } catch (e) {
      debugPrint('Failed to connect WebSocket: $e');
      if (mounted) setState(() => _wsConnected = false);
    }
  }

  EmergencyType _mapHazardType(String? hazard) {
    switch (hazard?.toLowerCase()) {
      case 'medical':
        return EmergencyType.medical;
      case 'police':
        return EmergencyType.police;
      case 'fire':
        return EmergencyType.fire;
      case 'flood':
      default:
        return EmergencyType.flood;
    }
  }

  double _getMarkerHue(EmergencyType type) {
    switch (type) {
      case EmergencyType.flood:
        return BitmapDescriptor.hueRed;
      case EmergencyType.medical:
        return BitmapDescriptor.hueBlue;
      case EmergencyType.police:
        return BitmapDescriptor.hueViolet;
      case EmergencyType.fire:
        return BitmapDescriptor.hueOrange;
    }
  }

  Color _getMarkerColor(EmergencyType type) {
    switch (type) {
      case EmergencyType.flood:
        return Colors.red;
      case EmergencyType.medical:
        return Colors.blue;
      case EmergencyType.police:
        return Colors.indigo;
      case EmergencyType.fire:
        return Colors.orange;
    }
  }

  Future<List<LatLng>> _getRoutePoints(LatLng start, LatLng end) async {
    // Simulate route calculation (in production, call your FastAPI /directions endpoint)
    // This creates a simple curved path between points
    const int steps = 20;
    final List<LatLng> points = [];

    for (int i = 0; i <= steps; i++) {
      final t = i / steps;
      final lat = start.latitude + (end.latitude - start.latitude) * t;
      final lng = start.longitude + (end.longitude - start.longitude) * t;

      // Add slight curve for realism
      final curveOffset = 0.0005 * (1 - (2 * t - 1).abs());
      points.add(LatLng(lat, lng + curveOffset));
    }

    return points;
  }

  void _drawRouteToSOS(SOSRequest sos) async {
    if (_currentLocation == null) return;

    // Clear previous routes
    _polylines.clear();

    // Get route points
    final routePoints = await _getRoutePoints(_currentLocation!, sos.location);

    // Add route polyline
    _polylines.add(
      Polyline(
        polylineId: PolylineId('route_to_${sos.phone}'),
        points: routePoints,
        color: Colors.blue,
        width: 5,
        patterns: [PatternItem.dash(20), PatternItem.gap(10)],
        jointType: JointType.round,
      ),
    );

    if (mounted) {
      setState(() {}); // Trigger rebuild to show polyline
    }
  }

  void _clearRoute() {
    _polylines.clear();
    setState(() {});
  }

  /// NEW: Cancel route and return to current location
  void _cancelRouteAndRecenter() {
    if (mounted) {
      _clearRoute();
      _recenterOnCurrentLocation();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Route cancelled')),
      );
    }
  }

  void _handleWebSocketMessage(dynamic event) {
    try {
      final decoded = jsonDecode(event as String);
      if (decoded is Map<String, dynamic> && decoded['type'] == 'sos') {
        final data = decoded['data'] as Map<String, dynamic>;
        final sos = SOSRequest(
          phone: (data['phone'] ?? 'N/A') as String,
          location: LatLng(
            (data['latitude'] as num).toDouble(),
            (data['longitude'] as num).toDouble(),
          ),
          type: _mapHazardType(data['hazard_type'] as String?),
          severity: (data['severity'] as num).toDouble(),
          timestamp: DateTime.tryParse(data['timestamp'] as String? ?? '') ?? DateTime.now(),
        );

        if (mounted) {
          setState(() {
            _activeSOS.add(sos);
            _markers.add(
              Marker(
                markerId: MarkerId(sos.phone + sos.timestamp.toIso8601String()),
                position: sos.location,
                infoWindow: InfoWindow(
                  title: 'SOS: ${sos.phone}',
                  snippet: '${sos.type.name.toUpperCase()} | ${(sos.severity * 10).toStringAsFixed(1)}/10',
                ),
                icon: BitmapDescriptor.defaultMarkerWithHue(_getMarkerHue(sos.type)),
              ),
            );
          });

          // Animate to SOS location
          _mapController?.animateCamera(CameraUpdate.newLatLngZoom(sos.location, 15));

          // Draw route from current location to SOS
          _drawRouteToSOS(sos);

          // Show dialog
          _showSOSDialog(sos);
        }
      }
    } catch (e, st) {
      debugPrint('Failed to parse WS message: $e');
      debugPrint(st.toString());
    }
  }

  Future<void> _showSOSDialog(SOSRequest sos) async {
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      builder: (context) => AlertDialog(
        title: Text('New SOS Alert', style: GoogleFonts.montserrat(fontWeight: FontWeight.bold)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Phone: ${sos.phone}', style: GoogleFonts.montserrat()),
            Text('Type: ${sos.type.name.toUpperCase()}', style: GoogleFonts.montserrat()),
            Text('Severity: ${(sos.severity * 10).toStringAsFixed(1)}/10', style: GoogleFonts.montserrat()),
            Text('Location: ${sos.location.latitude.toStringAsFixed(4)}, ${sos.location.longitude.toStringAsFixed(4)}', style: GoogleFonts.montserrat()),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Dismiss')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Navigate')),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Start Route'),
          ),
        ],
      ),
    );

    if (result == true && mounted) {
      _mapController?.animateCamera(CameraUpdate.newLatLngZoom(sos.location, 17));
    }
  }

  void _recenterOnCurrentLocation() {
    if (_mapController != null && _currentLocation != null && mounted) {
      _mapController!.animateCamera(CameraUpdate.newLatLngZoom(_currentLocation!, 15));
    }
  }

  @override
  Widget build(BuildContext context) {
    final themeProvider = Provider.of<ThemeProvider>(context);
    final isDarkMode = themeProvider.isDarkMode;

    return Scaffold(
      backgroundColor: isDarkMode ? AppColors.darkBackgroundDeep : AppColors.lightBackgroundPrimary,
      body: Stack(
        children: [
          GoogleMap(
            initialCameraPosition: CameraPosition(target: _defaultLocation, zoom: 13),
            onMapCreated: (controller) {
              _mapController = controller;
            },
            markers: _markers,
            polylines: _polylines,
            myLocationEnabled: true,
            myLocationButtonEnabled: false,
            zoomControlsEnabled: false,
            mapToolbarEnabled: false,
          ),

          // Top status bar - Fixed positioning
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: isDarkMode ? Colors.black : Colors.white,
                  border: Border(
                    bottom: BorderSide(
                      color: isDarkMode
                          ? Colors.white.withOpacity(0.1)
                          : Colors.black.withOpacity(0.05),
                    ),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.05),
                      blurRadius: 10,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    Icon(
                      _wsConnected ? Icons.wifi : Icons.wifi_off,
                      size: 20,
                      color: _wsConnected
                          ? Colors.green
                          : (isDarkMode
                          ? Colors.white.withOpacity(0.5)
                          : Colors.black.withOpacity(0.5)),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _wsConnected ? 'Online' : 'Offline',
                      style: GoogleFonts.montserrat(
                        fontSize: 12,
                        color: isDarkMode ? Colors.white : Colors.black,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Container(
                      width: 1,
                      height: 18,
                      color: (isDarkMode ? Colors.white : Colors.black)
                          .withOpacity(0.2),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      'SOS: ${_activeSOS.length}',
                      style: GoogleFonts.montserrat(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                        color: isDarkMode ? Colors.white : Colors.black,
                      ),
                    ),
                    if (_locationLoading) ...[
                      const SizedBox(width: 12),
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor:
                          const AlwaysStoppedAnimation<Color>(Colors.red),
                        ),
                      ),
                    ],
                    const Spacer(),
                    const ProfileDropdown(),
                  ],
                ),
              ),
            ),
          ),

          // Location info (when available) - Fixed safe positioning
          if (_currentLocation != null)
            Positioned(
              top: MediaQuery.of(context).padding.top + 60,
              left: 16,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: isDarkMode ? Colors.black87 : Colors.white,
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.1),
                      blurRadius: 10,
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.my_location, color: Colors.green, size: 16),
                    const SizedBox(width: 6),
                    Text(
                      '${_currentLocation!.latitude.toStringAsFixed(4)}, ${_currentLocation!.longitude.toStringAsFixed(4)}',
                      style: GoogleFonts.montserrat(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // NEW: Cancel Route Button - Shows only when route is active
          if (_polylines.isNotEmpty)
            Positioned(
              top: MediaQuery.of(context).padding.top + 120,
              right: 16,
              child: FloatingActionButton(
                mini: true,
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
                onPressed: _cancelRouteAndRecenter,
                tooltip: 'Cancel Route',
                child: const Icon(Icons.close, size: 20),
              ),
            ),

          // Recenter button
          Positioned(
            right: 16,
            bottom: MediaQuery.of(context).padding.bottom + 20,
            child: FloatingActionButton(
              mini: true,
              backgroundColor: isDarkMode ? Colors.grey[800] : Colors.white,
              elevation: 4,
              onPressed: _recenterOnCurrentLocation,
              child: Icon(
                Icons.my_location,
                color: isDarkMode ? Colors.white : Colors.black,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
