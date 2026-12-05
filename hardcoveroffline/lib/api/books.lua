local _t = require("hardcoveroffline/lib/table_util")
local Book = require("hardcoveroffline/lib/book")

-- Search and editions: what the matcher and the book card ask before anything is linked.
local Books = {}

local BOOK_FRAGMENT = [[
fragment BookParts on books {
  book_id: id
  title
  release_year
  users_read_count
  pages
  contributions: cached_contributors
  user_books(where: { user_id: { _eq: $userId }}) {
    id
  }
}]]

local EDITION_FRAGMENT = BOOK_FRAGMENT .. [[
fragment EditionParts on editions {
  id
  book {
    ...BookParts
  }
  edition_format
  language {
    code2
    language
  }
  pages
  release_date
  reading_format_id
  title
  users_count
}]]

function Books:hydrateBooks(ids, user_id)
  if #ids == 0 then
    return {}
  end
  local result, err = self:query([[
    query ($ids: [Int!], $userId: Int!) {
      books(where: { id: { _in: $ids }}) {
        ...BookParts
      }
    }
  ]] .. BOOK_FRAGMENT, { ids = ids, userId = user_id })
  if not result then
    return nil, err
  end
  local order = {}
  for i, id in ipairs(ids) do
    order[id] = i
  end
  local books = result.books or {}
  table.sort(books, function(a, b) return order[a.book_id] < order[b.book_id] end)
  return books
end

-- nil + err on a failed request, {} when nothing was found.
function Books:findBooks(title, author, user_id)
  if not title or title:match("^%s*$") then
    return {}
  end
  title = title:gsub(":.+", ""):gsub("^%s+", ""):gsub("%s+$", "")
  local result, err = self:query([[
    query ($query: String!) {
      search(query: $query, per_page: 25, page: 1, query_type: "Book") {
        ids
      }
    }]], { query = title .. " " .. (author or "") })
  if not result then
    return nil, err
  end
  local ids = _t.dig(result, "search", "ids") or {}
  return self:hydrateBooks(_t.map(ids, function(id) return tonumber(id) end), user_id)
end

local function normalizedEdition(edition)
  local result = edition.book
  result.edition_id = edition.id
  result.edition_format = Book:editionFormatName(edition.edition_format, edition.reading_format_id)
  result.release_year = edition.release_date and edition.release_date:match("^(%d%d%d%d)-")
  result.language = edition.language
  result.title = edition.title
  result.pages = edition.pages
  result.filetype = result.edition_format or "Physical Book"
  result.users_count = edition.users_count
  result.reading_format_id = edition.reading_format_id
  return result
end

-- Editions the user already has on the shelf come first, then ebooks, then the most popular.
function Books:findEditions(book_id, user_id)
  local result = self:query([[
    query ($id: Int!, $userId: Int!) {
      editions(where: { book_id: { _eq: $id }, _or: [{reading_format_id: { _is_null: true }},
        {reading_format_id: { _neq: 2 }}]}, order_by: { users_count: desc_nulls_last }) {
        ...EditionParts
      }
      user_books(where: { book_id: { _eq: $id }, user_id: { _eq: $userId }}) {
        edition_id
      }
    }]] .. EDITION_FRAGMENT, { id = book_id, userId = user_id })
  if not result or not result.editions then
    return {}
  end
  local owned = {}
  for _, user_book in ipairs(result.user_books or {}) do
    owned[user_book.edition_id] = true
  end
  local editions = result.editions
  table.sort(editions, function(a, b)
    if (owned[a.id] or false) ~= (owned[b.id] or false) then
      return owned[a.id] == true
    end
    if a.reading_format_id ~= b.reading_format_id then
      return a.reading_format_id == 4
    end
    return (a.users_count or 0) > (b.users_count or 0)
  end)
  return _t.map(editions, normalizedEdition)
end

function Books:findEditionsByIsbn(isbns)
  local result, err = self:query([[
    query ($isbns: [String!]) {
      editions(where: { _or: [{ isbn_13: { _in: $isbns }}, { isbn_10: { _in: $isbns }}]}) {
        id
        isbn_13
        isbn_10
        pages
        edition_format
        reading_format_id
        language {
          code2
        }
        book {
          id
          title
          contributions: cached_contributors
        }
      }
    }
  ]], { isbns = _t.map(isbns, tostring) })
  if not result or not result.editions then
    return nil, err
  end
  return result.editions
end

return Books
