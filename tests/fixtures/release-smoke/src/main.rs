// Synthetic release fixture: succeeds for any arguments (--version, --help).
fn main() {
    println!("{} {}", smoke_dual::name(), smoke_mpl::name());
    println!("{}", smoke_mit::name());
}
