fn main() {
    println!("{}", greeter::greeting("rust"));
}

#[cfg(test)]
mod tests {
    #[test]
    fn links_the_workspace_library() {
        assert_eq!(greeter::greeting("x"), "hello, x");
    }
}
