/// Offline Guard ports. Advancing the scheduler moves both clocks unless
/// the wall clock is adjusted separately to exercise discontinuities.
library;

import 'dart:async';
import 'dart:typed_data';

import '../../brain.dart';
import '../../callsathi_core.dart';
import '../../memory.dart' show AudioFiles;

class FakeScheduler implements BrainScheduler {
  FakeScheduler(this.clock);
  final FakeClock clock;
  int _elapsed=0;
  final _tasks=<({int due,int id,void Function() run})>[];
  int _nextId=0;

  @override
  int elapsedMs()=>_elapsed;

  @override
  void Function() schedule(Duration delay,void Function() callback) {
    final task=(id:++_nextId,due:_elapsed+delay.inMilliseconds.clamp(0,1<<50),run:callback);
    _tasks.add(task);
    return ()=>_tasks.remove(task);
  }

  void advance(Duration duration) {
    if(duration.isNegative) throw ArgumentError('Negative advance');
    final end=_elapsed+duration.inMilliseconds;
    while(_tasks.isNotEmpty) {
      final first=_tasks.reduce((a,b)=>a.due<=b.due ? a : b);
      if(first.due>end) break;
      _tasks.remove(first);
      _move(first.due);
      first.run();
    }
    _move(end);
  }

  void _move(int target) {
    clock.advance(Duration(milliseconds:target-_elapsed));
    _elapsed=target;
  }
}

class FakeCaptureControl implements CaptureControl {
  final starts=<({String token,int audioEpoch})>[];
  final stops=<({String token,int audioEpoch})>[];
  Completer<void>? startGate,stopGate;
  /// Thrown by [start], e.g. [CaptureDeclined] when call audio is off.
  Object? startError;
  @override
  Future<void> start({required String token,required int audioEpoch}) async {
    starts.add((token:token,audioEpoch:audioEpoch));
    await startGate?.future;
    final e=startError;
    if(e!=null) throw e;
  }
  @override
  Future<void> stop({required String token, required int audioEpoch}) async {
    stops.add((token:token, audioEpoch:audioEpoch));
    await stopGate?.future;
  }
}

class RecordingOverlay implements OverlaySink {
  final shows=<LiveCallView>[],updates=<LiveCallView>[];
  int dismissals=0,shields=0;
  Completer<void>? showGate;
  @override
  Future<void> show(LiveCallView view) async {
    shows.add(view);
    await showGate?.future;
  }
  @override
  Future<void> update(LiveCallView view) async =>updates.add(view);
  @override
  Future<void> dismiss() async { dismissals++; }
  @override
  Future<void> showOtpShield() async { shields++; }
}

class FakeCaptureFiles implements CaptureFiles,AudioFiles {
  final paths=<String,int>{};
  final opened=<String>[];
  Completer<void>? closeGate,openGate;
  bool failClose=false;

  @override
  Future<CaptureSink> open(String token) async {
    opened.add(token);
    await openGate?.future;
    final path='capture/$token.wav';
    paths['$path.part']=0;
    return _Sink(this,path);
  }
  @override
  Future<int> sweep({required Set<String> keepPaths}) async {
    final before=paths.length;
    paths.removeWhere((key,_)=>!keepPaths.contains(key));
    return before-paths.length;
  }
  @override
  Future<void> delete(String path) async { paths.remove(path); }
}

class _Sink implements CaptureSink {
  _Sink(this.files,this.path);
  final FakeCaptureFiles files;
  final String path;
  String get part=>'$path.part';
  @override
  void add(Uint8List pcm16le)=>files.paths[part]=files.paths[part]!+pcm16le.length;
  @override
  Future<String> close() async {
    await files.closeGate?.future;
    if(files.failClose) throw StateError('WAV unavailable');
    files.paths[path]=files.paths.remove(part)!;
    return path;
  }
  @override
  Future<void> discard()=>files.delete(part);
}
