pub fn answer() -> i32 {
    42
}

#[cfg(test)]
mod tests {
    #[test]
    fn net_connects() {
        panic!("deliberate failure");
    }

    #[test]
    fn answers() {
        assert_eq!(super::answer(), 42);
    }
}
