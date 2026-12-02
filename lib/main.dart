import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:verbal_crud/pages/queue.dart';
import 'package:verbal_crud/pages/recording.dart';
import 'package:verbal_crud/pages/transcript.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();

  // Only sign in the first time; later launches reuse the same anonymous uid.
  if (FirebaseAuth.instance.currentUser == null) {
    try {
      await FirebaseAuth.instance.signInAnonymously();
    } catch (_) {
      // Offline on first launch: the app still works locally.
    }
  }

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Verbal CRUD',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
      ),
      home: const RecordPage(),
      routes: {
        '/queue': (context) => const QueuePage(),
        '/record': (context) => const RecordPage(),
        '/transcript': (context) => const TranscriptPage(),
      },
    );
  }
}