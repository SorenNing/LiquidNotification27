#pragma once

#include <math.h>
#include <stdbool.h>

typedef struct {
    double x, y, width, height;
} LNStackRect;

static inline bool LNValidStackRect(LNStackRect rect) {
    return isfinite(rect.x) && isfinite(rect.y) &&
        isfinite(rect.width) && isfinite(rect.height) &&
        rect.width > 2.0 && rect.height > 2.0 &&
        isfinite(rect.x + rect.width) && isfinite(rect.y + rect.height);
}

// Geometry predicate for iOS 17 notification stacks (handles both 1st and 2nd rear
// cards tucked behind a front card, where iOS scales rear cards down to ~0.78-0.94x
// width and shifts their bottom edge down by ~6-36pt). Caller must also verify
// NCNotificationListView membership and that frontCell draws above rearCell.
static inline bool LNStackCoversRear(LNStackRect front, LNStackRect rear) {
    if (!LNValidStackRect(front) || !LNValidStackRect(rear)) return false;
    const double width = fmin(front.width, rear.width);
    const double height = fmin(front.height, rear.height);
    const double deltaX = (rear.x + rear.width * 0.5) - (front.x + front.width * 0.5);
    const double tail = (rear.y + rear.height) - (front.y + front.height);
    if (fabs(deltaX) > fmax(4.0, width * 0.06) ||
        rear.width < front.width * 0.72 ||
        rear.width > front.width * 1.05 ||
        tail < -height * 0.65 ||
        tail > fmax(fmin(48.0, height * 0.65), rear.height - front.height + 36.0)) {
        return false;
    }

    const double horizontal = fmin(front.x + front.width, rear.x + rear.width) - fmax(front.x, rear.x);
    const double vertical = fmin(front.y + front.height, rear.y + rear.height) - fmax(front.y, rear.y);
    return horizontal >= width * 0.85 && vertical >= height * 0.35;
}
