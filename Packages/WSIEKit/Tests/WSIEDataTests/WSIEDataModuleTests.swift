import Testing
@testable import WSIEData

@Test func grdbRunsAQuery() throws {
    #expect(try WSIEDataModule.selectOne() == 1)
}
