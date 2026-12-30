local ArchiveValues = {}

function ArchiveValues.is_valid_count(value)
  if type(value) ~= "number" then
    return false
  end
  if value ~= value then
    return false
  end
  if value == math.huge or value == -math.huge then
    return false
  end
  if value < 0 or value ~= math.floor(value) then
    return false
  end
  return true
end

function ArchiveValues.parse_stored_value(value)
  if value == nil then
    return 0, nil
  end
  if not ArchiveValues.is_valid_count(value) then
    return nil, "invalid_archive_value"
  end
  return value, nil
end

return ArchiveValues
