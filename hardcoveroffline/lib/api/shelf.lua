local json = require("json")

local unpack = unpack or table.unpack -- LuaJIT on the device, Lua 5.x under busted

-- The user's shelf: account, user_books, reads and journal entries. Every write returns nil + err on failure.
local Shelf = {}

local USER_BOOK_FRAGMENT = [[
fragment UserBookParts on user_books {
  id
  book_id
  status_id
  edition_id
  edition {
    pages
  }
  privacy_setting_id
  rating
  user_book_reads(order_by: {id: asc}) {
    id
    started_at
    finished_at
    progress_pages
    edition_id
  }
}]]

function Shelf:me()
  local result, err = self:query([[{
    me {
      id
      username
      account_privacy_setting_id
    }
  }]])
  local me = result and result.me and result.me[1]
  if not me then
    return nil, err
  end
  return me
end

-- Hardcover's Hasura may cap the rows of one answer: a whole library in one request could come back cut short
-- and read as books missing from the shelf. A chunk of book ids stays well under the cap.
local USER_BOOKS_CHUNK = 50

-- Unlike a single lookup, a failed request is nil + err; {} means none of the books is on the shelf.
function Shelf:findUserBooks(book_ids, user_id)
  local user_books = {}
  for first = 1, #book_ids, USER_BOOKS_CHUNK do
    local ids = { unpack(book_ids, first, first + USER_BOOKS_CHUNK - 1) }
    local result, err = self:query([[
      query ($ids: [Int!], $userId: Int!) {
        user_books(where: { book_id: { _in: $ids }, user_id: { _eq: $userId }}) {
          ...UserBookParts
        }
      }
    ]] .. USER_BOOK_FRAGMENT, { ids = ids, userId = user_id })
    if not result or not result.user_books then
      return nil, err
    end
    for _, user_book in ipairs(result.user_books) do
      table.insert(user_books, user_book)
    end
  end
  return user_books
end

function Shelf:insertUserBook(object)
  local result, err = self:mutate([[
    mutation ($object: UserBookCreateInput!) {
      insert_user_book(object: $object) {
        error
        user_book {
          ...UserBookParts
        }
      }
    }
  ]] .. USER_BOOK_FRAGMENT, { object = object }, "insert_user_book")
  return result and result.user_book, err
end

-- update_user_book by id is an assignment: a repeat after a lost answer is safe (v0).
function Shelf:updateUserBook(user_book_id, object)
  local result, err = self:mutate([[
    mutation ($id: Int!, $object: UserBookUpdateInput!) {
      update_user_book(id: $id, object: $object) {
        error
        user_book {
          ...UserBookParts
        }
      }
    }
  ]] .. USER_BOOK_FRAGMENT, { id = user_book_id, object = object }, "update_user_book")
  return result and result.user_book, err
end

function Shelf:updateRating(user_book_id, rating)
  if rating == 0 or rating == nil then
    rating = json.util.null
  end
  return self:updateUserBook(user_book_id, { rating = rating })
end

function Shelf:insertRead(user_book_id, dates)
  local result, err = self:mutate([[
    mutation ($id: Int!, $dates: DatesReadInput!) {
      insert_user_book_read(user_book_id: $id, user_book_read: $dates) {
        error
        id
      }
    }
  ]], { id = user_book_id, dates = dates }, "insert_user_book_read")
  return result and result.id, err
end

function Shelf:updateRead(read_id, dates)
  return self:mutate([[
    mutation ($id: Int!, $dates: DatesReadInput!) {
      update_user_book_read(id: $id, object: $dates) {
        error
        id
      }
    }
  ]], { id = read_id, dates = dates }, "update_user_book_read")
end

-- insert_reading_journal reports failures in `errors`, a list, and has no `error` field like the others.
function Shelf:createJournalEntry(object)
  local result, err = self:query([[
    mutation ($object: ReadingJournalCreateType!) {
      insert_reading_journal(object: $object) {
        errors
        id
      }
    }
  ]], { object = object })
  if not result then
    return nil, err
  end
  local response = result.insert_reading_journal or {}
  local errors = response.errors
  if response.id and not (type(errors) == "table" and #errors > 0) then
    return { id = response.id }
  end
  local message = type(errors) == "table" and errors[1] or "insert_reading_journal returned no id"
  return nil, { errors = { { message = tostring(message) } } }
end

-- The user's quotes and notes of one book, to tell whether an entry with a lost answer arrived.
function Shelf:findJournalEntries(book_id, user_id)
  local result, err = self:query([[
    query ($bookId: Int!, $userId: Int!) {
      reading_journals(where: { book_id: { _eq: $bookId }, user_id: { _eq: $userId },
        event: { _in: ["quote", "note"] } }) {
        id
        event
        entry
      }
    }
  ]], { bookId = book_id, userId = user_id })
  if not result or not result.reading_journals then
    return nil, err
  end
  return result.reading_journals
end

return Shelf
