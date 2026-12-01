package members

import (
	"context"
	"log"
	"time"
)

// Active and Expired are not opinions: they follow from the expiry date. The
// column is stored (queues, reports and the dashboard all filter on it), so it
// has to be brought up to date as days pass. Every other status — inactive,
// churned, frozen, terminated — is a decision somebody made, and is left alone.
//
// A membership that expires today is still active; it lapses tomorrow. That
// matches the renewals screen, which shows it as "due today".
const syncExpirySQL = `
	UPDATE members
	   SET status = CASE WHEN expiry_date < CURRENT_DATE THEN 'expired' ELSE 'active' END,
	       updated_at = NOW()
	 WHERE deleted_at IS NULL
	   AND expiry_date IS NOT NULL
	   AND ((status = 'active' AND expiry_date < CURRENT_DATE)
	     OR (status = 'expired' AND expiry_date >= CURRENT_DATE))`

// SyncAllExpiryStatuses brings every gym's members up to date. It is a system
// job with no tenant, which is why it does not use ScopedDB.
func (r *Repository) SyncAllExpiryStatuses(ctx context.Context) (int64, error) {
	res := r.db.WithContext(ctx).Exec(syncExpirySQL)
	return res.RowsAffected, res.Error
}

// syncExpiryStatus does the same for one member, straight after a write, so the
// desk does not see a stale status until the next sweep. The caller must already
// have established that the member belongs to the current gym.
func (r *Repository) syncExpiryStatus(ctx context.Context, memberID int64) error {
	return r.db.WithContext(ctx).Exec(syncExpirySQL+` AND id = ?`, memberID).Error
}

// RunExpiryStatusSync sweeps once immediately, then every interval until ctx is
// cancelled. A failed sweep is logged and retried on the next tick.
func (r *Repository) RunExpiryStatusSync(ctx context.Context, interval time.Duration) {
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		if n, err := r.SyncAllExpiryStatuses(ctx); err != nil {
			log.Printf("member status sync: %v", err)
		} else if n > 0 {
			log.Printf("member status sync: updated %d member(s)", n)
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}
