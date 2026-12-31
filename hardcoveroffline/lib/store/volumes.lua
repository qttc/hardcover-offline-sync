-- Store part: volume groups, several local files sent as one Hardcover read. Mixed into store.lua.
local Volumes = {}

function Volumes:booksLinkedTo(hc_book_id)
  return self.queryRows([[
    SELECT book.id AS book_id, book.title, book.md5 FROM link JOIN book ON book.id = link.book_id
    WHERE link.active = 1 AND link.hc_book_id = ? ORDER BY book.id
  ]], hc_book_id)
end

-- The group is keyed by its first member's book_id; a book joining a grouped one takes that key.
function Volumes:joinVolumeGroup(book_id, volume_of)
  local other = self.queryRow("SELECT volume_group FROM link WHERE book_id = ? AND active = 1", volume_of)
  local group = other and other.volume_group or volume_of
  self.run("UPDATE link SET volume_group = ? WHERE active = 1 AND book_id IN (?, ?)", group, book_id, volume_of)
end

-- The other members stay grouped; one left alone is a book alone again (volumeGroup gives nil).
function Volumes:leaveVolumeGroup(book_id)
  self.run("UPDATE link SET volume_group = NULL WHERE book_id = ? AND active = 1", book_id)
end

-- Members in reading order; a volume without reading days goes last.
function Volumes:volumeGroup(book_id)
  local members = self.queryRows([[
    SELECT book.id AS book_id, book.title, book.pages,
      substr(min(action.key), 7) AS first_day, substr(max(action.key), 7) AS last_day,
      min(action.occurred_at) AS first_at, max(action.occurred_at) AS last_at
    FROM link JOIN book ON book.id = link.book_id
      LEFT JOIN action ON action.link_id = link.id AND action.type = 'day' AND action.state != 'superseded'
    WHERE link.active = 1
      AND link.volume_group = (SELECT volume_group FROM link WHERE book_id = ? AND active = 1)
    GROUP BY book.id ORDER BY first_day IS NULL, first_day, book.id
  ]], book_id)
  return #members > 1 and members or nil
end

-- A volume group is one book under its lead, the last volume; leads caches it per group.
function Volumes:leadOf(row, leads)
  if not row.volume_group then
    return row
  end
  if not leads[row.volume_group] then
    local members = self:volumeGroup(row.book_id)
    leads[row.volume_group] = members and members[#members] or row
  end
  return leads[row.volume_group]
end

-- The first and last reading day of a book's active link, as timestamps: what dates its status events.
function Volumes:readingSpan(book_id)
  return self.queryRow([[
    SELECT min(action.occurred_at) AS first_at, max(action.occurred_at) AS last_at
    FROM link JOIN action ON action.link_id = link.id
    WHERE link.book_id = ? AND link.active = 1 AND action.type = 'day' AND action.state != 'superseded'
  ]], book_id)
end

return Volumes
