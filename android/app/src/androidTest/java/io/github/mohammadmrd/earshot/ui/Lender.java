package io.github.mohammadmrd.earshot.ui;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.database.Cursor;
import android.database.MatrixCursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.HashSet;
import java.util.Set;

/**
 * An app that lends files, well or badly: content://…/kind/key/name. Kinds: file, once (the second reader is refused),
 * stall (a pipe that says nothing after the start), endless, broken. In Java, because it runs in a process without the app's
 * libraries.
 */
public class Lender extends ContentProvider {
    private static final Set<String> read = new HashSet<>();
    @Override public boolean onCreate() { return true; }
    @Override public Cursor query(Uri uri, String[] columns, String where, String[] args, String order) {
        String name = uri.getPathSegments().size() > 2 ? uri.getPathSegments().get(2) : "";
        MatrixCursor c = new MatrixCursor(new String[] {"_display_name"});
        c.addRow(new Object[] {name});
        return c;
    }
    @Override public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        String kind = uri.getPathSegments().get(0);
        if (kind.equals("broken")) throw new FileNotFoundException("broken");
        synchronized (read) { if (!read.add(uri.toString()) && kind.equals("once")) throw new SecurityException("Only once."); }
        try {
            if (kind.equals("stall") || kind.equals("endless")) {
                ParcelFileDescriptor[] pipe = ParcelFileDescriptor.createPipe();
                new Thread(() -> {
                    try (OutputStream out = new ParcelFileDescriptor.AutoCloseOutputStream(pipe[1])) {
                        do out.write(new byte[4096]); while (kind.equals("endless"));
                        Thread.sleep(60_000);
                    } catch (IOException | InterruptedException ignored) {}
                }).start();
                return pipe[0];
            }
            File f = new File(getContext().getCacheDir(), "sound.wav");
            if (!f.exists()) try (OutputStream out = new FileOutputStream(f)) { 
                int size = 32000 * 20;
                ByteBuffer head = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN);
                head.put("RIFF".getBytes()).putInt(36 + size).put("WAVEfmt ".getBytes()).putInt(16).putShort((short) 1).putShort((short) 1);
                head.putInt(16000).putInt(32000).putShort((short) 2).putShort((short) 16).put("data".getBytes()).putInt(size);
                out.write(head.array()); out.write(new byte[size]);
            }
            return ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY);
        } catch (IOException e) { throw new FileNotFoundException(e.getMessage()); }
    }
    @Override public String getType(Uri uri) { return "audio/x-wav"; }
    @Override public Uri insert(Uri uri, ContentValues v) { return null; }
    @Override public int delete(Uri uri, String s, String[] a) { return 0; }
    @Override public int update(Uri uri, ContentValues v, String s, String[] a) { return 0; }
}
