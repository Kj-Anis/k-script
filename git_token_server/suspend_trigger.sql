-- Immediate suspension propagation from the KM fleet pool to the user's token.
--
-- KM writes github_accounts.status = 'suspend' directly when a GitHub account
-- is suspended. This trigger then (inside the same Turso statement) marks the
-- linked token INVALID, removes its TOKEN_VERIFIED credit and rebuilds the
-- owner's balance so the GitToken app sees the rejection on its next poll —
-- no Node.js background scanning loop is required.
DROP TRIGGER IF EXISTS trg_pool_suspend_reject_token;
CREATE TRIGGER trg_pool_suspend_reject_token
AFTER UPDATE OF status ON github_accounts
FOR EACH ROW
WHEN NEW.status = 'suspend'
  AND OLD.status <> 'suspend'
  AND NEW.tokenId IS NOT NULL
  AND NEW.tokenId <> ''
BEGIN
  UPDATE tokens
  SET status = 'INVALID',
      rewardAmount = 0,
      verifiedAt = COALESCE(NEW.updatedAt, strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
      failureReason = COALESCE(NULLIF(TRIM(NEW.lastResult), ''), 'GitHub account is suspended.'),
      lastCheckedAt = COALESCE(NEW.updatedAt, strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
      updatedAt = COALESCE(NEW.updatedAt, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
  WHERE id = NEW.tokenId;

  DELETE FROM transactions
  WHERE tokenId = NEW.tokenId AND type = 'TOKEN_VERIFIED';

  UPDATE balances
  SET available = MAX(0, ROUND((
        (SELECT COALESCE(SUM(amount), 0) FROM transactions
          WHERE userId = balances.userId AND type = 'TOKEN_VERIFIED') -
        (SELECT COALESCE(SUM(amount), 0) FROM transactions
          WHERE userId = balances.userId AND type = 'WITHDRAWAL')
      ), 2)),
      totalEarned = ROUND((
        SELECT COALESCE(SUM(amount), 0) FROM transactions
        WHERE userId = balances.userId AND type = 'TOKEN_VERIFIED'
      ), 2),
      thisMonthEarned = ROUND((
        SELECT COALESCE(SUM(amount), 0) FROM transactions
        WHERE userId = balances.userId AND type = 'TOKEN_VERIFIED'
          AND substr(timestamp, 1, 7) = substr(NEW.updatedAt, 1, 7)
      ), 2),
      withdrawn = ROUND((
        SELECT COALESCE(SUM(amount), 0) FROM transactions
        WHERE userId = balances.userId AND type = 'WITHDRAWAL'
      ), 2),
      monthKey = substr(NEW.updatedAt, 1, 7),
      updatedAt = COALESCE(NEW.updatedAt, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
  WHERE userId = (SELECT userId FROM tokens WHERE id = NEW.tokenId);
END;
