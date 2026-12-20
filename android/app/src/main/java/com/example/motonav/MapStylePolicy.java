package com.example.motonav;

/** Map content policy, independent of Android so every style can be tested. */
public final class MapStylePolicy {
    public static final int ORIGINAL = 0;
    public static final int VICE_CITY = 1;
    public static final int MINIMAL = 5;
    public static final int SATELLITE = 10;
    public static final int DRAGON_RADAR = 11;
    public static final int GTA6 = 14;
    public static final int VECTOR_3D = 15;
    public static final int GLASS_DAY_NIGHT = 16;
    public static final int VICE_GLASS = 17;

    private MapStylePolicy() {}

    public static boolean isValid(int theme) {
        return theme == ORIGINAL
            || theme == VICE_CITY
            || theme == MINIMAL
            || theme == SATELLITE
            || theme == DRAGON_RADAR
            || theme == GTA6
            || theme == VECTOR_3D
            || theme == GLASS_DAY_NIGHT
            || theme == VICE_GLASS;
    }

    public static int normalize(int theme) {
        return isValid(theme) ? theme : VICE_CITY;
    }

    public static boolean isSatellite(int theme) {
        return theme == SATELLITE;
    }

    public static boolean usesBuildings(int theme) {
        return theme == VICE_CITY
            || theme == GTA6
            || theme == VECTOR_3D
            || theme == GLASS_DAY_NIGHT
            || theme == VICE_GLASS;
    }

    public static String cacheKey(int theme, boolean buildings) {
        if (theme == ORIGINAL) return "amap-original-v1";
        if (theme == MINIMAL) return "amap-roads-only-v1";
        if (theme == SATELLITE) return "amap-sat-v1";
        return buildings ? "amap-buildings-v1" : "amap-sdk-v3";
    }

    public static boolean usesBasemap(int theme) {
        return theme != DRAGON_RADAR;
    }

    public static boolean usesAmapCapture(int theme) {
        return usesBasemap(theme);
    }
}
