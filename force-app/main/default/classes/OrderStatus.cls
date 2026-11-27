/**
 * Order lifecycle rule. Statuses only move forward along this list ("returned" is last
 * and may follow "sent" or "cleared"), so the position alone decides which of two
 * statuses is newer, independently of arrival order or sender clocks.
 */
public with sharing class OrderStatus {
    private static final List<String> LIFECYCLE = new List<String>{
        'created', 'inProgress', 'waitingForParticipant', 'sent', 'cleared', 'returned'
    };

    public static Boolean isKnown(String status) {
        // List.indexOf is case-sensitive, unlike Apex string equality.
        return rank(status) >= 0;
    }

    public static Boolean advances(String current, String candidate) {
        return rank(candidate) > rank(current);
    }

    private static Integer rank(String status) {
        for (Integer i = 0; i < LIFECYCLE.size(); i++) {
            if (LIFECYCLE[i].equals(status)) {
                return i;
            }
        }
        return -1;
    }
}
