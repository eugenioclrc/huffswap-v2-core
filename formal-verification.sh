## need --storage-layout=generic flag to work!
# halmos needs the AST in the artifacts; a cached `forge test` build doesn't have it
forge build --ast
halmos --storage-layout=generic --ffi
