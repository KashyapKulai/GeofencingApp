import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:workmanager/workmanager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';

final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
    FlutterLocalNotificationsPlugin();

const String geofenceStorageKey = 'geofences_v1';
const String workTaskName = 'periodic_geofence_check';

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    // Background isolate — initialize required plugins here
    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    const InitializationSettings initializationSettings = InitializationSettings(
      android: initializationSettingsAndroid,
    );
    await flutterLocalNotificationsPlugin.initialize(initializationSettings);

    // Load geofences from SharedPreferences
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? geofencesJson = prefs.getString(geofenceStorageKey);

    if (geofencesJson == null || geofencesJson.isEmpty) {
      print('[BG] No geofences saved.');
      return Future.value(true);
    }

    final List<dynamic> geofencesData = jsonDecode(geofencesJson);
    final List<_Geofence> geofences =
        geofencesData.map((e) => _Geofence.fromMap(e)).toList();

    // Get current position
    Position pos;
    try {
      pos = await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.best);
    } catch (e) {
      print('[BG] Could not get position: $e');
      return Future.value(true);
    }

    final double userLat = pos.latitude;
    final double userLon = pos.longitude;

    bool insideAny = false;
    for (final g in geofences) {
      final double distance = Geolocator.distanceBetween(
        g.lat,
        g.lon,
        userLat,
        userLon,
      );
      print('[BG] Distance to ${g.id}: $distance m (radius ${g.radius})');
      if (distance <= g.radius) {
        insideAny = true;
        break;
      }
    }

    if (!insideAny) {
      // Send notification - user is outside all geofences
      const AndroidNotificationDetails androidPlatformChannelSpecifics =
          AndroidNotificationDetails(
        'geofence_channel',
        'Geofence Notifications',
        channelDescription: 'Notifies when user is outside all geofences',
        importance: Importance.high,
        priority: Priority.high,
        playSound: true,
      );
      const NotificationDetails platformChannelSpecifics =
          NotificationDetails(android: androidPlatformChannelSpecifics);

      await flutterLocalNotificationsPlugin.show(
        0,
        'Geofence Alert',
        'You are outside all defined geofences.',
        platformChannelSpecifics,
      );
      print('[BG] Notification shown: outside all geofences');
    } else {
      // Send notification - user is inside all geofences
      const AndroidNotificationDetails androidPlatformChannelSpecifics =
          AndroidNotificationDetails(
        'geofence_channel',
        'Geofence Notifications',
        channelDescription: 'Notifies when user is inside all geofences',
        importance: Importance.high,
        priority: Priority.high,
        playSound: true,
      );
      const NotificationDetails platformChannelSpecifics =
          NotificationDetails(android: androidPlatformChannelSpecifics);

      await flutterLocalNotificationsPlugin.show(
        0,
        'Geofence Alert',
        'You are inside one of the defined geofences.',
        platformChannelSpecifics,
      );
      print('[BG] Notification shown: inside all geofences');
    }

    return Future.value(true);
  });
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize notifications
  const AndroidInitializationSettings initializationSettingsAndroid =
      AndroidInitializationSettings('@mipmap/ic_launcher');
  const InitializationSettings initializationSettings = InitializationSettings(
    android: initializationSettingsAndroid,
  );
  await flutterLocalNotificationsPlugin.initialize(initializationSettings);

  // Initialize Workmanager
  await Workmanager().initialize(
    callbackDispatcher,
    isInDebugMode: true,
  );

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Multi-Geofence Demo',
      theme: ThemeData(primarySwatch: Colors.blue),
      home: const GeofenceMapScreen(),
    );
  }
}

class _Geofence {
  final String id; // uuid
  final double lat;
  final double lon;
  final double radius; // meters

  _Geofence({
    required this.id,
    required this.lat,
    required this.lon,
    required this.radius,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'lat': lat,
        'lon': lon,
        'radius': radius,
      };

  factory _Geofence.fromMap(Map<String, dynamic> m) => _Geofence(
        id: m['id'],
        lat: (m['lat'] as num).toDouble(),
        lon: (m['lon'] as num).toDouble(),
        radius: (m['radius'] as num).toDouble(),
      );
}

class GeofenceMapScreen extends StatefulWidget {
  const GeofenceMapScreen({super.key});

  @override
  State<GeofenceMapScreen> createState() => _GeofenceMapScreenState();
}

class _GeofenceMapScreenState extends State<GeofenceMapScreen> {
  final MapController mapController = MapController();
  final Uuid uuid = const Uuid();

  LatLng? userLocation;
  bool locationInitialized = false;

  List<_Geofence> geofences = [];
  bool addMode = false;
  double newFenceRadius = 100;

  @override
  void initState() {
    super.initState();
    _initEverything();
  }

  Future<void> _initEverything() async {
    await _checkAndRequestPermissions();
    await _loadGeofences();
    await _moveToCurrentLocation();
  }

  Future<void> _checkAndRequestPermissions() async {
    // Request foreground location
    if (await Permission.location.isDenied) {
      await Permission.location.request();
    }

    // Request background location 
    if (await Permission.locationAlways.isDenied) {
      await Permission.locationAlways.request();
    }

    // Request notification
    if (await Permission.notification.isDenied) {
      await Permission.notification.request();
    }
  }

  Future<void> _moveToCurrentLocation() async {
    try {
      Position pos = await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.best);
      userLocation = LatLng(pos.latitude, pos.longitude);
      setState(() {
        locationInitialized = true;
      });
      mapController.move(userLocation!, 15);
    } catch (e) {
      print('[UI] Could not get location: $e');
    }
  }

  Future<void> _loadGeofences() async {
    final prefs = await SharedPreferences.getInstance();
    final String? jsonStr = prefs.getString(geofenceStorageKey);
    if (jsonStr == null) return;
    try {
      final List<dynamic> data = jsonDecode(jsonStr);
      setState(() {
        geofences = data.map((e) => _Geofence.fromMap(e)).toList();
      });
    } catch (e) {
      print('[UI] Failed to parse saved geofences: $e');
    }
  }

  Future<void> _saveGeofences() async {
    final prefs = await SharedPreferences.getInstance();
    final String jsonStr = jsonEncode(geofences.map((g) => g.toMap()).toList());
    await prefs.setString(geofenceStorageKey, jsonStr);
  }

  void _onMapTap(TapPosition tapPos, LatLng point) async {
    if (!addMode) return;

    final newFence = _Geofence(
      id: uuid.v4(),
      lat: point.latitude,
      lon: point.longitude,
      radius: newFenceRadius,
    );

    setState(() {
      geofences.add(newFence);
      addMode = false; // exit add mode after placing
    });

    await _saveGeofences();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Geofence added and saved')),
    );

    // Register/update periodic background task
    await _registerBackgroundTask();
  }

  Future<void> _registerBackgroundTask() async {
    // Cancel previous then register new
    await Workmanager().cancelAll();

    // Workmanager supports periodic tasks with minimum 15 minutes on Android.
    await Workmanager().registerPeriodicTask(
      "geofence_periodic",
      workTaskName,
      frequency: const Duration(minutes: 15),
      initialDelay: const Duration(seconds: 10),
      constraints: Constraints(
        networkType: NetworkType.notRequired,
        requiresBatteryNotLow: false,
        requiresCharging: false,
        requiresDeviceIdle: false,
        requiresStorageNotLow: false,
      ),
    );
  }

  Future<void> _deleteGeofence(String id) async {
    setState(() {
      geofences.removeWhere((g) => g.id == id);
    });
    await _saveGeofences();
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Geofence deleted')));
    await _registerBackgroundTask();
  }

  Future<void> _updateGeofenceRadius(String id, double newRadius) async {
    final idx = geofences.indexWhere((g) => g.id == id);
    if (idx == -1) return;
    setState(() {
      geofences[idx] = _Geofence(
          id: geofences[idx].id,
          lat: geofences[idx].lat,
          lon: geofences[idx].lon,
          radius: newRadius);
    });
    await _saveGeofences();
  }

  Widget _buildGeofenceList() {
    if (geofences.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(16.0),
        child: Text('No geofences added. Tap Add and then tap map to place.'),
      );
    }

    return ListView.builder(
      shrinkWrap: true,
      itemCount: geofences.length,
      itemBuilder: (context, i) {
        final g = geofences[i];
        return Card(
          child: ListTile(
            title: Text('Fence ${i + 1} — ${g.radius.toStringAsFixed(0)} m'),
            subtitle: Text('Lat: ${g.lat.toStringAsFixed(5)}, Lon: ${g.lon.toStringAsFixed(5)}'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.my_location),
                  onPressed: () {
                    mapController.move(LatLng(g.lat, g.lon), 16);
                  },
                ),
                IconButton(
                  icon: const Icon(Icons.delete),
                  onPressed: () => _deleteGeofence(g.id),
                ),
              ],
            ),
            onTap: () async {
              // Edit radius inline with a dialog
              double newRadius = g.radius;
              final val = await showDialog<double>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('Edit radius (meters)'),
                  content: StatefulBuilder(builder: (context, setState) {
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Slider(
                          min: 50,
                          max: 2000,
                          divisions: 39,
                          value: newRadius,
                          label: '${newRadius.toStringAsFixed(0)} m',
                          onChanged: (v) => setState(() => newRadius = v),
                        ),
                        Text('${newRadius.toStringAsFixed(0)} m'),
                      ],
                    );
                  }),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Cancel')),
                    ElevatedButton(
                        onPressed: () => Navigator.pop(context, newRadius),
                        child: const Text('Save')),
                  ],
                ),
              );

              if (val != null) {
                await _updateGeofenceRadius(g.id, val);
                await _registerBackgroundTask();
              }
            },
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Multi-Geofence Map'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _moveToCurrentLocation,
            tooltip: 'Recenter to current location',
          ),
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: () async {
              // Open app settings for battery optimizations / background perms
              await openAppSettings();
            },
          )
        ],
      ),
      body: Column(
        children: [
          Expanded(
            flex: 3,
            child: FlutterMap(
              mapController: mapController,
              options: MapOptions(
                initialCenter: userLocation ?? LatLng(20.5937, 78.9629),
                initialZoom: locationInitialized ? 15 : 5,
                onTap: _onMapTap,
              ),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.example.multigeofence',
                ),
                if (userLocation != null)
                  MarkerLayer(
                    markers: [
                      Marker(
                        point: userLocation!,
                        width: 40,
                        height: 40,
                        child: Icon(Icons.location_pin),
                      )
                    ],
                  ),
                if (geofences.isNotEmpty)
                  CircleLayer(
                    circles: geofences
                        .map((g) => CircleMarker(
                              point: LatLng(g.lat, g.lon),
                              color: Colors.blue.withOpacity(0.25),
                              borderStrokeWidth: 2,
                              borderColor: Colors.blue,
                              radius: g.radius,
                              useRadiusInMeter: true,
                            ))
                        .toList(),
                  ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(8.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton.icon(
                            icon: const Icon(Icons.add_location_alt),
                            label: Text(addMode ? 'Tap map to place' : 'Add Geofence'),
                            onPressed: () {
                              setState(() {
                                addMode = !addMode;
                              });
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton.icon(
                          icon: const Icon(Icons.notifications),
                          label: const Text('Start Background'),
                          onPressed: () async {
                            await _registerBackgroundTask();
                            ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('Background task registered (runs every 15 min).')));
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (addMode)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('New fence radius:'),
                          Slider(
                            min: 50,
                            max: 2000,
                            divisions: 39,
                            value: newFenceRadius,
                            label: '${newFenceRadius.toStringAsFixed(0)} m',
                            onChanged: (v) => setState(() => newFenceRadius = v),
                          ),
                          Text('${newFenceRadius.toStringAsFixed(0)} m'),
                        ],
                      ),
                    const Divider(),
                    const Text('Saved Geofences:', style: TextStyle(fontWeight: FontWeight.bold)),
                    _buildGeofenceList(),
                    const SizedBox(height: 12),
                    const Text('Notes:', style: TextStyle(fontWeight: FontWeight.bold)),
                    const Text('- Background checks use Workmanager and run ~every 15 minutes on Android.'),
                    const Text('- For reliable background location on Android you need ACCESS_BACKGROUND_LOCATION and to exempt battery optimizations.'),
                    const Text('- Test on a real device (emulator location simulation is limited).'),
                    const SizedBox(height: 12),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          // Quick action: clear all geofences
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Clear all geofences?'),
              content: const Text('This will remove all saved geofences permanently.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('No')),
                ElevatedButton(onPressed: () => Navigator.pop(context, true), child: const Text('Yes')),
              ],
            ),
          );
          if (confirmed == true) {
            setState(() => geofences.clear());
            await _saveGeofences();
            await Workmanager().cancelAll();
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('All geofences cleared')));
          }
        },
        label: const Text('Clear All'),
        icon: const Icon(Icons.delete_sweep),
      ),
    );
  }
}
