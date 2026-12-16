package com.smt510.uitest;

import android.app.Activity;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.os.Bundle;
import android.util.Log;
import android.view.View;
import android.view.WindowManager;

public final class PatternActivity extends Activity {
    private static final String TAG = "SMT510_UI_TEST";

    @Override
    public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        setContentView(new Pattern(this));
    }

    @Override
    public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        Log.i(TAG, "pattern activity focused=" + focused);
    }

    private static final class Pattern extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private boolean reportedDraw;
        private boolean alternate;

        Pattern(Context context) {
            super(context);
            setOnClickListener(view -> {
                alternate = !alternate;
                Log.i(TAG, "pattern activity received tap");
                invalidate();
            });
        }

        @Override
        protected void onDraw(Canvas canvas) {
            super.onDraw(canvas);
            int width = getWidth();
            int height = getHeight();
            paint.setColor(alternate ? Color.MAGENTA : Color.YELLOW);
            canvas.drawRect(0, 0, width, height / 2.0f, paint);
            paint.setColor(alternate ? Color.GREEN : Color.CYAN);
            canvas.drawRect(0, height / 2.0f, width, height, paint);
            paint.setColor(Color.BLACK);
            paint.setTextAlign(Paint.Align.CENTER);
            paint.setTextSize(width / 15.0f);
            canvas.drawText("ANDROID TEST SURFACE", width / 2.0f, height / 2.0f, paint);
            if (!reportedDraw) {
                Log.i(TAG, "pattern onDraw " + width + "x" + height
                        + " hardwareAccelerated=" + canvas.isHardwareAccelerated());
                reportedDraw = true;
            }
        }
    }
}
