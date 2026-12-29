///|
pub suberror InvalidSkill {
  InvalidSkill(String)
}

///|
impl Show for InvalidSkill with fn output(self, logger) {
  let InvalidSkill(message) = self
  logger.write_string(message)
}

///|
pub const MaxArchiveSize : Int32 = 20 * 1024 * 1024

///|
pub const MaxExpandedSize : Int32 = 50 * 1024 * 1024

///|
pub struct Archive {
  name : String
  description : String
  contents : ArrayView[@zip.Entry]
}

///|
pub fn valid_name(name : String) -> Bool {
  !name.is_empty() &&
  name.length() <= 64 &&
  !name.has_prefix("-") &&
  !name.has_suffix("-") &&
  !name.contains("--") &&
  name.iter().all(c => c is ('a'..<='z' | '0'..<='9' | '-'))
}

///|
pub fn parse_version(version : String) -> @semver.Version raise InvalidSkill {
  @semver.Version::parse(version) catch {
    _ => raise InvalidSkill("Version must be a complete SemVer, such as 1.0.0")
  }
}

///|
pub fn validate_path(path : String) -> Unit raise InvalidSkill {
  if path.is_empty() ||
    path.length() > 1024 ||
    path.iter().any(c => c < ' ' || c == '\\' || c == ':' || c == '\u{7f}') {
    raise InvalidSkill("Invalid archive path: \{path}")
  }
  let parts = path.trim_end(chars="/").split("/")
  for part in parts {
    if part.is_empty() ||
      part == "." ||
      part == ".." ||
      part.has_suffix(".") ||
      part.has_suffix(" ") {
      raise InvalidSkill("Invalid archive path: \{path}")
    }
  }
}

///|
fn metadata(readme : String) -> Json raise InvalidSkill {
  let lines = readme.split("\n").collect()
  guard lines.length() >= 3 && lines[0].trim_end(chars="\r") == "---" else {
    raise InvalidSkill("SKILL.md must start with YAML frontmatter")
  }
  let yaml_lines : Array[String] = []
  let mut closed = false
  for line in lines[1:] {
    if line.trim_end(chars="\r") == "---" {
      closed = true
      break
    }
    yaml_lines.push(line.to_owned())
  }
  if !closed {
    raise InvalidSkill("SKILL.md frontmatter is missing its closing ---")
  }
  let documents = @yaml.Yaml::load_from_string(yaml_lines.join("\n")) catch {
    _ => raise InvalidSkill("Invalid YAML in SKILL.md")
  }
  guard documents is [Map(fields)] else {
    raise InvalidSkill("SKILL.md frontmatter must be a single YAML mapping")
  }
  guard fields.get("name") is Some(String(name)) && valid_name(name) else {
    raise InvalidSkill(
      "name must be 1–64 lowercase letters, digits or single hyphens, without leading or trailing hyphens",
    )
  }
  guard fields.get("description") is Some(String(description)) &&
    !description.trim().is_empty() &&
    description.iter().count() <= 1024 else {
    raise InvalidSkill(
      "description must be a non-empty string of at most 1024 characters",
    )
  }
  documents[0].to_json()
}

///|
pub fn validate(data : Bytes) -> Archive raise InvalidSkill {
  let limits = @zip.ReadLimits(
    max_package_bytes=MaxArchiveSize,
    max_entries=2000,
    max_entry_uncompressed_bytes=MaxExpandedSize,
    max_total_uncompressed_bytes=MaxExpandedSize,
  )
  let archive = @zip.read_all(data, limits~) catch {
    @zip.ZipError(LimitExceeded(kind=PackageBytes, ..), _) =>
      raise InvalidSkill("Archive exceeds 20 MiB")
    @zip.ZipError(LimitExceeded(kind=Entries, ..), _) =>
      raise InvalidSkill("Archive exceeds 2000 entries")
    @zip.ZipError(LimitExceeded(..), _) =>
      raise InvalidSkill("Expanded archive exceeds 50 MiB")
    _ => raise InvalidSkill("Invalid ZIP archive or checksum")
  }
  // Core resolves ZIP64 fields. Check the original count and offset markers
  // in the end record immediately preceding the validated archive comment.
  let end = data.length() - archive.comment().length() - 22
  if data[end + 10:] is [u16le(0xffff), ..] ||
    data[end + 16:] is [u32le(0xffffffff), ..] {
    raise InvalidSkill("ZIP64 archives are not supported")
  }
  let contents = archive.entries()
  let seen : Map[String, Bool] = Map([])
  for entry in contents {
    let kind = (entry.external_attributes() >> 16) & 0xf000U
    if kind != 0U && kind != 0x8000U && kind != 0x4000U {
      raise InvalidSkill("Only regular files and directories may be published")
    }
    let path = entry.name()
    validate_path(path)
    let key = path.trim_end(chars="/").to_owned().to_lower()
    if seen.contains(key) {
      raise InvalidSkill("Duplicate archive path: \{path}")
    }
    seen[key] = !path.has_suffix("/")
    if path == "SKILL.md" && entry.data().length() > 256 * 1024 {
      raise InvalidSkill("SKILL.md exceeds 256 KiB")
    }
  }
  for entry in contents {
    let parts = entry.name().trim_end(chars="/").split("/").collect()
    let mut parent = ""
    for index, part in parts {
      if index == parts.length() - 1 {
        break
      }
      parent = if parent.is_empty() {
        part.to_owned()
      } else {
        "\{parent}/\{part}"
      }
      if seen.get(parent.to_lower()) is Some(true) {
        raise InvalidSkill(
          "Archive path is both a file and a directory: \{parent}",
        )
      }
    }
  }
  guard archive.get("SKILL.md") is Some(content) else {
    raise InvalidSkill("Archive must contain SKILL.md at its root")
  }
  let readme = @utf8.decode(content) catch {
    _ => raise InvalidSkill("SKILL.md must be valid UTF-8")
  }
  let meta = metadata(readme)
  guard meta is { "name": String(name), "description": String(description), .. } else {
    raise InvalidSkill("Invalid skill metadata")
  }
  { name, description, contents, }
}
