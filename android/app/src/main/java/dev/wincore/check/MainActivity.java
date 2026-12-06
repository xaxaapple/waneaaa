package dev.wincore.check;

import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Typeface;
import android.os.Build;
import android.os.Bundle;
import android.system.Os;
import android.system.OsConstants;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileReader;
import java.io.InputStream;
import java.io.FileOutputStream;
import java.io.OutputStream;
import java.io.InputStreamReader;
import java.util.concurrent.TimeUnit;

/**
 * Runs the JIT core's unit tests on this phone, as this app (untrusted_app SELinux domain),
 * by exec'ing the test executables that ship in nativeLibraryDir. Answers: does translated
 * code run here, is the memfd dual mapping allowed, does the software MMU work on this CPU.
 */
public class MainActivity extends Activity {
    private static final String[] TESTS = {"classify", "jit_region", "operands", "jit", "mem", "mmu", "exc"};
    private static final String[] TITLES = {
        "decoder", "JIT memory (memfd RX+RW)", "operands", "JIT blocks", "memory ops", "software MMU", "exceptions/timers"};

    private TextView view;
    private ScrollView scroll;
    private Button runButton;
    private Button bootButton;
    private ImageView shotView;
    private final StringBuilder log = new StringBuilder();
    private volatile boolean running;

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(24, 48, 24, 24);

        TextView title = new TextView(this);
        title.setText("WinCore Check");
        title.setTextSize(22);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        root.addView(title);

        LinearLayout buttons = new LinearLayout(this);
        buttons.setOrientation(LinearLayout.HORIZONTAL);
        buttons.setGravity(Gravity.START);
        runButton = new Button(this);
        runButton.setText("Run checks");
        runButton.setOnClickListener(new View.OnClickListener() {
            @Override public void onClick(View v) { start(); }
        });
        Button copy = new Button(this);
        copy.setText("Copy log");
        copy.setOnClickListener(new View.OnClickListener() {
            @Override public void onClick(View v) {
                ClipboardManager cm = (ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
                cm.setPrimaryClip(ClipData.newPlainText("wincore-log", log.toString()));
                Toast.makeText(MainActivity.this, "Log copied", Toast.LENGTH_SHORT).show();
            }
        });
        Button share = new Button(this);
        share.setText("Share");
        share.setOnClickListener(new View.OnClickListener() {
            @Override public void onClick(View v) {
                Intent i = new Intent(Intent.ACTION_SEND);
                i.setType("text/plain");
                i.putExtra(Intent.EXTRA_TEXT, log.toString());
                startActivity(Intent.createChooser(i, "Share log"));
            }
        });
        bootButton = new Button(this);
        bootButton.setText("Boot UEFI");
        bootButton.setOnClickListener(new View.OnClickListener() {
            @Override public void onClick(View v) { startBoot(); }
        });
        buttons.addView(runButton);
        buttons.addView(bootButton);
        buttons.addView(copy);
        buttons.addView(share);
        root.addView(buttons);

        shotView = new ImageView(this);
        shotView.setAdjustViewBounds(true);
        shotView.setMaxHeight(520);
        root.addView(shotView);

        scroll = new ScrollView(this);
        view = new TextView(this);
        view.setTypeface(Typeface.MONOSPACE);
        view.setTextSize(11);
        view.setTextIsSelectable(true);
        scroll.addView(view);
        root.addView(scroll, new LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.MATCH_PARENT));
        setContentView(root);

        start();
    }

    private void start() {
        if (running) return;
        running = true;
        runButton.setEnabled(false);
        log.setLength(0);
        new Thread(new Runnable() {
            @Override public void run() {
                try {
                    runAll();
                } catch (Throwable t) {
                    append("\nEXCEPTION: " + t + "\n");
                }
                running = false;
                runOnUiThread(new Runnable() {
                    @Override public void run() { runButton.setEnabled(true); }
                });
            }
        }).start();
    }

    private void append(final String s) {
        synchronized (log) { log.append(s); }
        runOnUiThread(new Runnable() {
            @Override public void run() {
                synchronized (log) { view.setText(log.toString()); }
                scroll.post(new Runnable() {
                    @Override public void run() { scroll.fullScroll(View.FOCUS_DOWN); }
                });
            }
        });
    }

    private static String readFirstLine(String path) {
        try (BufferedReader r = new BufferedReader(new FileReader(path))) {
            String l = r.readLine();
            return l == null ? "" : l.replace("\0", "").trim();
        } catch (Exception e) {
            return "(" + e.getClass().getSimpleName() + ")";
        }
    }

    private static String cpuinfoField(String key) {
        try (BufferedReader r = new BufferedReader(new FileReader("/proc/cpuinfo"))) {
            StringBuilder sb = new StringBuilder();
            String l;
            java.util.LinkedHashSet<String> seen = new java.util.LinkedHashSet<>();
            while ((l = r.readLine()) != null) {
                if (l.startsWith(key)) seen.add(l.substring(l.indexOf(':') + 1).trim());
            }
            for (String s : seen) { if (sb.length() > 0) sb.append(", "); sb.append(s); }
            return sb.toString();
        } catch (Exception e) {
            return "(" + e.getClass().getSimpleName() + ")";
        }
    }

    private void deviceInfo() {
        StringBuilder sb = new StringBuilder();
        sb.append("== Device\n");
        sb.append(Build.MANUFACTURER).append(' ').append(Build.MODEL).append(" (").append(Build.DEVICE).append(")\n");
        sb.append("Android ").append(Build.VERSION.RELEASE).append(" / API ").append(Build.VERSION.SDK_INT).append('\n');
        if (Build.VERSION.SDK_INT >= 31) sb.append("SoC: ").append(Build.SOC_MANUFACTURER).append(' ').append(Build.SOC_MODEL).append('\n');
        sb.append("ABIs: ").append(String.join(",", Build.SUPPORTED_ABIS)).append('\n');
        sb.append("Kernel: ").append(System.getProperty("os.version")).append('\n');
        try { sb.append("Page size: ").append(Os.sysconf(OsConstants._SC_PAGESIZE)).append('\n'); } catch (Throwable t) { }
        sb.append("SELinux context: ").append(readFirstLine("/proc/self/attr/current")).append('\n');
        sb.append("CPU implementer: ").append(cpuinfoField("CPU implementer")).append('\n');
        sb.append("CPU part: ").append(cpuinfoField("CPU part")).append('\n');
        sb.append("/dev/kvm: ").append(new File("/dev/kvm").exists() ? "present" : "absent").append('\n');
        sb.append("nativeLibraryDir: ").append(getApplicationInfo().nativeLibraryDir).append("\n\n");
        append(sb.toString());
    }

    private static String signalName(int code) {
        switch (code - 128) {
            case 4: return "SIGILL (illegal instruction)";
            case 6: return "SIGABRT";
            case 7: return "SIGBUS";
            case 9: return "SIGKILL";
            case 11: return "SIGSEGV";
            case 31: return "SIGSYS (blocked syscall)";
            default: return "signal " + (code - 128);
        }
    }

    private void runAll() throws Exception {
        deviceInfo();
        int passed = 0;
        StringBuilder summary = new StringBuilder();
        for (int i = 0; i < TESTS.length; i++) {
            String name = TESTS[i];
            append("== " + name + "  (" + TITLES[i] + ")\n");
            final StringBuilder buf = new StringBuilder();
            int code = runOne(name, buf);
            String[] lines = buf.toString().split("\n");
            int from = Math.max(0, lines.length - 8);
            for (int k = from; k < lines.length; k++) append("  " + lines[k] + "\n");
            String verdict;
            if (code == 0) { verdict = "PASS"; passed++; }
            else if (code == -1) verdict = "NOT RUN";
            else if (code == -2) verdict = "TIMEOUT";
            else if (code > 128) verdict = "CRASH: " + signalName(code);
            else verdict = "FAIL (exit " + code + ")";
            append("  => " + verdict + "\n\n");
            summary.append(String.format("%-11s %s\n", name, verdict));
        }
        append("== Summary: " + passed + "/" + TESTS.length + " passed\n" + summary + "\n");
        if (passed == TESTS.length) append("All good: translated code runs on this phone as an ordinary app.\n");
        else append("Press Copy log / Share and send me the text.\n");
    }

    /** Returns exit code, -1 if the file is missing, -2 on timeout. */
    private int runOne(String name, final StringBuilder out) throws Exception {
        File f = new File(getApplicationInfo().nativeLibraryDir, "libtest_" + name + ".so");
        if (!f.exists()) {
            out.append("missing: ").append(f).append('\n');
            return -1;
        }
        // Some tests use deep recursion / big frames: raise the stack limit if the hard limit allows.
        ProcessBuilder pb = new ProcessBuilder("/system/bin/sh", "-c",
            "ulimit -s 65520 2>/dev/null; exec \"$0\"", f.getPath());
        pb.redirectErrorStream(true);
        final Process p = pb.start();
        Thread reader = new Thread(new Runnable() {
            @Override public void run() {
                try (InputStream in = p.getInputStream()) {
                    byte[] bb = new byte[4096];
                    int n;
                    while ((n = in.read(bb)) > 0) {
                        synchronized (out) { out.append(new String(bb, 0, n)); }
                    }
                } catch (Exception ignored) { }
            }
        });
        reader.start();
        boolean done = p.waitFor(180, TimeUnit.SECONDS);
        if (!done) {
            p.destroyForcibly();
            reader.join(2000);
            return -2;
        }
        reader.join(3000);
        return p.exitValue();
    }

    // ---------------------------------------------------------------- UEFI boot check

    private void startBoot() {
        if (running) return;
        running = true;
        runButton.setEnabled(false);
        bootButton.setEnabled(false);
        log.setLength(0);
        new Thread(new Runnable() {
            @Override public void run() {
                try {
                    deviceInfo();
                    bootUefi();
                } catch (Throwable t) {
                    append("\nEXCEPTION: " + t + "\n");
                }
                running = false;
                runOnUiThread(new Runnable() {
                    @Override public void run() {
                        runButton.setEnabled(true);
                        bootButton.setEnabled(true);
                    }
                });
            }
        }).start();
    }

    private File copyAsset(String name, boolean force) throws Exception {
        File out = new File(getFilesDir(), name);
        if (!force && out.exists() && out.length() == 64L * 1024 * 1024) return out;
        try (InputStream in = getAssets().open(name); OutputStream o = new FileOutputStream(out)) {
            byte[] b = new byte[1 << 20];
            int n;
            while ((n = in.read(b)) > 0) o.write(b, 0, n);
        }
        return out;
    }

    private void bootUefi() throws Exception {
        append("== Boot real UEFI (EDK2) in the JIT VM\n");
        long t0 = System.nanoTime();
        File code = copyAsset("code.fd", false);
        File vars = copyAsset("vars.fd", true); // fresh NVRAM every run
        File shot = new File(getFilesDir(), "shot.png");
        shot.delete();
        append(String.format("firmware ready (%d ms)\n", (System.nanoTime() - t0) / 1000000));

        File exe = new File(getApplicationInfo().nativeLibraryDir, "libwinvm_cli.so");
        if (!exe.exists()) { append("missing: " + exe + "\n"); return; }
        ProcessBuilder pb = new ProcessBuilder("/system/bin/sh", "-c",
            "ulimit -s 65520 2>/dev/null; exec \"$0\" \"$@\"", exe.getPath(),
            "--bios", code.getPath(), "--vars", vars.getPath(),
            "--ram", "2048", "--cpus", "1", "--jit-mb", "256",
            "--seconds", "40", "--screenshot", shot.getPath(), "--screenshot-after", "30");
        pb.redirectErrorStream(true);
        final long start = System.nanoTime();
        Process p = pb.start();
        long tBanner = -1, tFb = -1, tPxe = -1;
        StringBuilder shown = new StringBuilder();
        try (BufferedReader r = new BufferedReader(new InputStreamReader(p.getInputStream()))) {
            String line;
            while ((line = r.readLine()) != null) {
                String clean = line.replaceAll("\u001B\\[[0-9;=?]*[A-Za-z]", "").replace("\r", "").trim();
                if (clean.isEmpty()) continue;
                long ms = (System.nanoTime() - start) / 1000000;
                if (tBanner < 0 && clean.startsWith("UEFI firmware")) tBanner = ms;
                if (tFb < 0 && clean.contains("ramfb configured")) tFb = ms;
                if (tPxe < 0 && clean.contains("Start PXE over IPv4")) tPxe = ms;
                if (clean.length() > 110) clean = clean.substring(0, 110) + "...";
                append(String.format("  [%5d ms] %s\n", ms, clean));
            }
        }
        boolean done = p.waitFor(60, TimeUnit.SECONDS);
        if (!done) p.destroyForcibly();
        int code2 = done ? p.exitValue() : -2;
        append("\n== Result\n");
        append("UEFI banner after: " + (tBanner < 0 ? "never" : tBanner + " ms") + "\n");
        append("framebuffer after: " + (tFb < 0 ? "never" : tFb + " ms") + "\n");
        append("boot manager (PXE) after: " + (tPxe < 0 ? "never" : tPxe + " ms") + "\n");
        append("exit: " + (code2 > 128 ? "CRASH " + signalName(code2) : String.valueOf(code2)) + "\n");
        if (shot.exists()) {
            final Bitmap bmp = BitmapFactory.decodeFile(shot.getPath());
            runOnUiThread(new Runnable() {
                @Override public void run() { shotView.setImageBitmap(bmp); }
            });
            append("screenshot shown above\n");
        } else {
            append("no screenshot\n");
        }
        if (tBanner >= 0 && tFb >= 0) append("\nUEFI boots on this phone. Copy log / Share and send it to me.\n");
    }
}
