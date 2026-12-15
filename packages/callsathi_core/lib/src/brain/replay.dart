/// A replay can never be wired to an outgoing SMS transport. Its database
/// is independent even when the scripted number matches a real Person.
library;

import 'dart:math';
import 'dart:typed_data';

import '../../callsathi_core.dart';
import '../../memory.dart';
import 'ports.dart';

final class ReplaySmsGateway implements SmsGateway {
  int sends = 0;
  @override
  Future<SmsSendResult> send(String toE164, String body) async {
    sends++;
    return SmsSendResult.sent;
  }
}

final class ReplaySandbox {
  ReplaySandbox({required Clock clock, required this.realtimeFactory, required this.llm}) {
    final random=Random.secure();
    final gate=PrivateGate.withKey(database,Uint8List.fromList(List.generate(32,(_)=>random.nextInt(256))));
    memory=MemoryStore(database,gate:gate,clock:clock);
  }
  final RealtimeFactory realtimeFactory;
  final LlmClient llm;
  final database=MemoryDatabase.inMemory();
  late final MemoryStore memory;
  final sms=ReplaySmsGateway();
  int shields=0;
  void close()=>database.close();
}

/// PCM16 mono 16 kHz RIFF/WAVE, including files with extra metadata chunks.
Uint8List replayPcm(Uint8List wav) {
  final data=ByteData.sublistView(wav);
  String tag(int offset)=>String.fromCharCodes(wav,offset,offset+4);
  if(wav.length<44 || tag(0)!='RIFF' || tag(8)!='WAVE') throw const FormatException('Expected a WAV');
  var valid=false;
  for(var pos=12;pos+8<=wav.length;) {
    final kind=tag(pos);
    final length=data.getUint32(pos+4,Endian.little);
    pos+=8;
    if(pos+length>wav.length) break;
    if(kind=='fmt ' && length>=16) {
      valid=data.getUint16(pos,Endian.little)==1 && data.getUint16(pos+2,Endian.little)==1 &&
          data.getUint32(pos+4,Endian.little)==16000 && data.getUint16(pos+14,Endian.little)==16;
    }
    if(kind=='data' && valid && length>0 && length.isEven) return Uint8List.sublistView(wav,pos,pos+length);
    pos+=length+(length&1);
  }
  throw const FormatException('Expected 16 kHz mono PCM16 audio');
}
