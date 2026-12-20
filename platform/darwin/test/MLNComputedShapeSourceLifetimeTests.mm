#import <XCTest/XCTest.h>
#import <MapLibre.h>
#import "MLNSource_Private.h"
#include <mln/style/sources/custom_geometry_source.hpp>
#include <mln/tile/tile_id.hpp>

@interface MLNComputedShapeSourceFetchOperation : NSOperation
- (instancetype)initForSource:(MLNComputedShapeSource *)source tile:(const mln::CanonicalTileID &)tile;
@end

@interface MLNObservedFetchOperation : MLNComputedShapeSourceFetchOperation
@property(nonatomic, strong) dispatch_semaphore_t startReturned;
@end
@implementation MLNObservedFetchOperation
- (void)start {
  [super start];
  dispatch_semaphore_signal(self.startReturned);
}
@end

@interface MLNObservedComputedSource : MLNComputedShapeSource
@property(nonatomic) NSUInteger nativeReads;
@property(nonatomic) BOOL readOffMain;
@end
@implementation MLNObservedComputedSource
- (mln::style::Source *)rawSource {
  self.nativeReads++;
  self.readOffMain |= !NSThread.isMainThread;
  return [super rawSource];
}
@end

@interface MLNEmptyComputedData : NSObject <MLNComputedShapeSourceDataSource>
@end
@implementation MLNEmptyComputedData
- (NSArray<MLNShape<MLNFeature> *> *)featuresInTileAtX:(NSUInteger)x y:(NSUInteger)y zoomLevel:(NSUInteger)z {
  return @[];
}
@end

@interface MLNComputedShapeSourceLifetimeTests : XCTestCase
@end
@implementation MLNComputedShapeSourceLifetimeTests

- (void)runPendingDeliveryCancelled:(BOOL)cancel destroyed:(BOOL)destroy {
  XCTAssertTrue(NSThread.isMainThread);
  auto native = std::make_unique<mln::style::CustomGeometrySource>("test", mln::style::CustomGeometrySource::Options{});
  MLNObservedComputedSource *source = [[MLNObservedComputedSource alloc] initWithRawSource:native.get() stylable:nil];
  MLNEmptyComputedData *data = [MLNEmptyComputedData new];
  source.dataSource = data;
  MLNObservedFetchOperation *operation = [[MLNObservedFetchOperation alloc] initForSource:source tile:mln::CanonicalTileID(0, 0, 0)];
  source.nativeReads = 0;
  source.readOffMain = NO;
  operation.startReturned = dispatch_semaphore_create(0);
  NSOperationQueue *queue = [NSOperationQueue new];
  [queue addOperation:operation];
  // Hold the main queue until start returned: delivery is queued but has not run.
  XCTAssertEqual(dispatch_semaphore_wait(operation.startReturned, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)), 0L);
  XCTAssertTrue(operation.executing);
  XCTAssertFalse(operation.finished);
  XCTAssertTrue([queue.operations containsObject:operation]);
  if (cancel) [queue cancelAllOperations];
  if (destroy) native.reset();
  NSPredicate *finished = [NSPredicate predicateWithBlock:^BOOL(id value, NSDictionary *bindings) {
    return [(NSOperation *)value isFinished];
  }];
  XCTestExpectation *done = [[XCTNSPredicateExpectation alloc] initWithPredicate:finished object:operation];
  [self waitForExpectations:@[done] timeout:2];
  XCTAssertFalse(source.readOffMain);
  XCTAssertEqual(source.nativeReads, cancel ? 0UL : 1UL);
  XCTAssertEqual(operation.cancelled, cancel);
}

- (void)testCancelledTileCanBeRequestedAgain {
  auto native = std::make_unique<mln::style::CustomGeometrySource>("test", mln::style::CustomGeometrySource::Options{});
  MLNObservedComputedSource *source = [[MLNObservedComputedSource alloc] initWithRawSource:native.get() stylable:nil];
  MLNEmptyComputedData *data = [MLNEmptyComputedData new];
  source.dataSource = data;
  NSOperationQueue *queue = [NSOperationQueue new];
  NSMutableArray<NSOperation *> *operations = [NSMutableArray new];
  source.nativeReads = 0;
  for (NSUInteger i = 0; i < 2; ++i) {
    MLNObservedFetchOperation *operation = [[MLNObservedFetchOperation alloc] initForSource:source tile:mln::CanonicalTileID(0, 0, 0)];
    operation.startReturned = dispatch_semaphore_create(0);
    [operations addObject:operation];
    [queue addOperation:operation];
    XCTAssertEqual(dispatch_semaphore_wait(operation.startReturned, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)), 0L);
    if (i == 0) [queue cancelAllOperations];
  }
  NSPredicate *finished = [NSPredicate predicateWithBlock:^BOOL(id value, NSDictionary *bindings) {
    for (NSOperation *operation in value) if (!operation.finished) return NO;
    return YES;
  }];
  XCTestExpectation *done = [[XCTNSPredicateExpectation alloc] initWithPredicate:finished object:operations];
  [self waitForExpectations:@[done] timeout:2];
  XCTAssertEqual(source.nativeReads, 1UL);
  XCTAssertTrue(operations[0].cancelled);
  XCTAssertFalse(operations[1].cancelled);
  XCTAssertFalse(source.readOffMain);
}

- (void)testQueuedDeliveryRemainsCancellable { [self runPendingDeliveryCancelled:YES destroyed:NO]; }
- (void)testDestroyedNativeSourceIsNotDereferenced { [self runPendingDeliveryCancelled:NO destroyed:YES]; }
- (void)testHealthyDeliveryCompletes { [self runPendingDeliveryCancelled:NO destroyed:NO]; }
@end
