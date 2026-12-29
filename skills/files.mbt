///|
async fn pack_directory(directory : String) -> Bytes {
  if @fs.kind(directory, follow_symlink=false) != Directory {
    raise ClientError("Publish a regular directory, not a symbolic link")
  }
  let archive = @zip.Archive()
  let mut total = 0
  async fn visit(relative : String) -> Unit {
    let path = if relative.is_empty() {
      directory
    } else {
      "\{directory}/\{relative}"
    }
    for entry in @fs.readdir(path, include_hidden=true, sort=true) {
      if [".git", ".mooncakes", "_build"].contains(entry) {
        continue
      }
      let name = if relative.is_empty() {
        entry
      } else {
        "\{relative}/\{entry}"
      }
      validate_path(name)
      let source = "\{directory}/\{name}"
      if archive.entries().length() >= 2000 {
        raise ClientError("Skill exceeds 2000 entries")
      }
      match @fs.kind(source, follow_symlink=false) {
        Directory => {
          archive.insert("\{name}/", b"", compression=Store)
          visit(name)
        }
        Regular => {
          let size = @fs.file_size(source)
          if size > (MaxExpandedSize - total).to_int64() {
            raise ClientError("Skill exceeds 50 MiB")
          }
          let data = @fs.read_binary(source)
          total += data.length()
          if total > MaxExpandedSize {
            raise ClientError("Skill exceeds 50 MiB")
          }
          archive.insert(name, data)
        }
        _ =>
          raise ClientError(
            "Only regular files and directories may be published: \{name}",
          )
      }
    }
  }
  visit("")
  @zip.write(archive, max_output_bytes=MaxArchiveSize)
}

///|
pub async fn Archive::extract(self : Archive, directory : String) -> Unit {
  // Reserve a fresh directory before writing; existing files, symlinks and
  // directories are never followed or overwritten.
  @fs.mkdir(directory, allow_existing=false)
  let mut complete = false
  defer (if !complete { @fs.remove(directory, recursive=true) })
  for entry in self.contents {
    let name = entry.name()
    let destination = "\{directory}/\{name}"
    if name.has_suffix("/") {
      @fs.mkdir(destination, recursive=true, allow_existing=true)
    } else {
      if name.rev_split_once("/") is Some((parent, _)) {
        @fs.mkdir("\{directory}/\{parent}", recursive=true, allow_existing=true)
      }
      @fs.write_binary(destination, entry.data(), create_mode=CreateNew)
    }
  }
  complete = true
}
