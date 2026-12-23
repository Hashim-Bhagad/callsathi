package com.callsathi.app.callaudio;

import android.os.ParcelFileDescriptor;

/** The app's line to CallAudioService, which runs in a shell process. */
interface ICallAudio {
    int version() = 1;

    /** Opens the call's two voices. Read PCM16 LE, 16 kHz, stereo from the pipe. */
    ParcelFileDescriptor start() = 2;

    /** Returns once the call is let go. */
    void stop() = 3;

    /** Shizuku's reserved "destroy" number: end the process. */
    void destroy() = 16777114;
}
