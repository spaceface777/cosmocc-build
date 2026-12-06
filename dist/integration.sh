# Shared by early userspace staging and the final bundle. The upstream wrappers
# are needed while building the new drivers, but are never release payload.
drop_upstream_wrappers() {
  rm -f "$1/bin/cosmocc" "$1/bin/cosmoc++" \
    "$1/bin/unknown-unknown-cosmo-cc" "$1/bin/unknown-unknown-cosmo-c++" \
    "$1/bin/cosmoar" "$1/bin/cosmoranlib"
}

gcc_driver_aliases() {
  echo 'cc c++ gcc g++ gcc-ar gcc-nm gcc-ranlib gcov gcov-dump gcov-tool'
}

gcc_binutils_aliases() {
  echo 'ar ranlib nm objcopy objdump readelf strip addr2line c++filt size strings as ld'
}

clang_generic_aliases() {
  echo 'cc c++ ar ranlib nm objcopy objdump readelf strip addr2line c++filt size ld'
}

# Early userspace is shared across flavors. Exclude every name that final
# integration can replace with an alias, before choosing canonical executables.
# If a flavor retains a regular file under one of these names, the residual
# compressor will still include its exact tested record.
drop_early_aliases() {
  local n
  drop_upstream_wrappers "$1"
  for n in $(gcc_driver_aliases) $(gcc_binutils_aliases) $(clang_generic_aliases) tar; do
    rm -f "$1/bin/$n"
  done
}
